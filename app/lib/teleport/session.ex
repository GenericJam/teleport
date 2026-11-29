defmodule Teleport.Session do
  @moduledoc """
  One pairing with another phone, from invite to goodbye: the signaling
  connection, the `MobWebrtc` peer, the `"tp"` data channel (`Teleport.Wire`:
  names, chat, delivery acks, call control), the voice (`MobWebrtc.Audio`)
  and the video (`Teleport.Camera` out, `MobWebrtc.Video` in).

  There is one session at a time, registered as `Teleport.Session`; it
  outlives the screens that show it (Share invite → Verify → Chat → Voice).
  Screens `subscribe/1` and get `{:teleport_session, pid, snapshot}` after
  every change (see `t:snapshot/0`). Screens drive it with casts, so a
  session blocked on the network never stalls the UI. It stops on `leave/1`.

  ## Pairing (docs/contracts.md §1, §3)

  The host creates a room and connects; the guest connects with the code.
  The host is always the offerer: on `peer_joined`, or straight away when
  its welcome says `peer_present` (it reconnected while the guest stayed).
  The host adds its audio and video tracks and the `"tp"` channel before
  offering; the guest answers with a fresh peer, adding its tracks after the
  offer so the answer is `sendrecv` on the offered transceivers. Both pin
  video to H264 (`video_codec: :h264`), what `MobWebrtc.send_h264/4` sends.
  Candidates trickle both ways; those that arrive before the remote
  description wait for it.

  The safety words come from the two DTLS fingerprints in the local and
  remote SDP (`Teleport.SafetyWords`); the route from the selected
  candidate pair (`Teleport.Route`), rechecked every few seconds.

  ## Voice calls

  The audio track is negotiated with the pairing, so a call is only
  `{:call, ...}` messages on the channel: `start_voice` rings the other side
  (`call: :incoming` there), `accept` makes both sides `:active`, `decline`
  and `end` go back to `:idle`. `MobWebrtc.Audio` runs only while a call is
  active: with the microphone when it's granted, receive-only when denied.
  Mute is `MobWebrtc.Audio.set_muted/2` (Opus silence, continuous
  timestamps, the microphone stays open) plus a `media` message so the other
  side can show it.

  ## Video

  The video track is negotiated with the pairing too, so turning the camera
  on never renegotiates. In an active call, `set_camera(true)` (once the
  camera permission is granted) starts the camera's H264 stream; each frame
  it sends this process goes out with `MobWebrtc.send_h264/4`, a keyframe
  request from the other phone (RTCP PLI) asks the encoder for one, and a
  `media` message tells the other phone the camera is on. The other phone's
  video is decoded into the `MobWebrtc.VideoView` named `remote_view/0` by a
  `MobWebrtc.Video`, running while a call is active. The camera stops
  wherever the call ends (`end_call_state/1`): hanging up, the peer leaving,
  a failure, the app going to the background, `leave/1`.

  ## Options

  `:role` (`:host` or `:guest`), `:code` (the guest's), `:name` (this
  phone's display name, sent in `hello`), `:signal_url` (default
  `config :teleport, :signal_url`). Seams for tests: `:signal` (default
  `Teleport.Signal.WebSocket`), `:audio` (default `MobWebrtc.Audio`),
  `:camera` (default `Teleport.Camera`), `:peer_opts` (extra
  `MobWebrtc.start_peer/1` options), `:name_as` (register under another
  name, or `nil` for none).
  """

  use GenServer

  require Logger

  alias Teleport.{Route, SafetyWords, Wire}
  alias Teleport.Signal.Message

  @channel "tp"
  @route_ms 5_000
  @stats_ms 1_000
  @remote_view :remote_video
  # The camera's stream (docs/contracts.md §2): portrait, sized for a call.
  @video_stream [width: 480, height: 640, fps: 24, bitrate: 800_000]
  @app_version Mix.Project.config()[:version]

  @type status ::
          :creating
          | :connecting
          | :waiting
          | :negotiating
          | :connected
          | :reconnecting
          | :peer_left
          | :failed
          | :ended
  @type chat_message :: %{
          id: String.t(),
          text: String.t(),
          ts: integer(),
          from: :me | :peer,
          delivered: boolean()
        }
  @type snapshot :: %{
          status: status(),
          role: :host | :guest | nil,
          code: String.t() | nil,
          join_url: String.t() | nil,
          signaling: :connecting | :connected | :closed,
          channel: :closed | MobWebrtc.channel_state(),
          my_name: String.t(),
          peer_name: String.t() | nil,
          safety_words: [String.t()] | nil,
          route: Route.t(),
          messages: [chat_message()],
          call: :idle | :outgoing | :incoming | :active,
          call_started_at: integer() | nil,
          mic: :unknown | :granted | :denied,
          muted: boolean(),
          peer_muted: boolean(),
          audio: map() | nil,
          camera: boolean(),
          facing: :front | :back,
          camera_access: :unknown | :granted | :denied,
          remote_camera: boolean(),
          video: map() | nil,
          notice: String.t() | nil,
          error: String.t() | nil,
          verified: boolean(),
          connection: non_neg_integer()
        }

  # -- API ---------------------------------------------------------------------

  @doc "Starts a session, ending any running one first."
  @spec start(keyword()) :: GenServer.on_start()
  def start(opts) do
    name = Keyword.get(opts, :name_as, __MODULE__)
    if name, do: leave(name)
    GenServer.start(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc "The running session, or nil."
  @spec whereis() :: pid() | nil
  def whereis, do: Process.whereis(__MODULE__)

  @doc "Sends `pid` the session's snapshots from now on; returns the current one."
  @spec subscribe(GenServer.server(), pid()) :: {:ok, snapshot()} | {:error, :no_session}
  def subscribe(session \\ __MODULE__, pid \\ self()) do
    {:ok, GenServer.call(session, {:subscribe, pid})}
  catch
    :exit, {:noproc, _} -> {:error, :no_session}
  end

  @spec snapshot(GenServer.server()) :: snapshot()
  def snapshot(session \\ __MODULE__), do: GenServer.call(session, :snapshot)

  @spec send_chat(GenServer.server(), String.t()) :: :ok
  def send_chat(session \\ __MODULE__, text), do: cast(session, {:send_chat, text})

  @doc "Starts a voice call (rings the other phone)."
  def start_call(session \\ __MODULE__), do: cast(session, {:call, :start_voice})
  def accept_call(session \\ __MODULE__), do: cast(session, {:call, :accept})
  def decline_call(session \\ __MODULE__), do: cast(session, {:call, :decline})
  def end_call(session \\ __MODULE__), do: cast(session, {:call, :end})

  @doc "The microphone permission's answer; a call's audio waits for it."
  def set_mic(session \\ __MODULE__, result) when result in [:granted, :denied],
    do: cast(session, {:mic, result})

  def set_muted(session \\ __MODULE__, muted) when is_boolean(muted),
    do: cast(session, {:muted, muted})

  @doc "The camera permission's answer; the camera waits for it."
  def set_camera_access(session \\ __MODULE__, result) when result in [:granted, :denied],
    do: cast(session, {:camera_access, result})

  @doc "Turns this phone's camera on or off in an active call; the other phone is told."
  def set_camera(session \\ __MODULE__, on) when is_boolean(on), do: cast(session, {:camera, on})

  @doc "Switches between the front and the back camera (the next stream's, when off)."
  def flip_camera(session \\ __MODULE__), do: cast(session, :flip_camera)

  @doc "The id of the `MobWebrtc.VideoView` the other phone's video is decoded into."
  def remote_view, do: @remote_view

  @doc "Clears the one-off notice (a declined call, say) once shown."
  def clear_notice(session \\ __MODULE__), do: cast(session, :clear_notice)

  @doc """
  The person confirmed the safety words of `connection` (the snapshot's
  `connection`, shown with those words). Chat and calls stay closed until
  then, and close again when the peer connection is replaced (someone else
  took the other slot, or the other phone came back); a confirmation of the
  connection it replaced is ignored.
  """
  def verify(session \\ __MODULE__, connection), do: cast(session, {:verify, connection})

  @doc "Says goodbye on the channel and to the server, closes everything, stops."
  @spec leave(GenServer.server()) :: :ok
  def leave(session \\ __MODULE__) do
    GenServer.call(session, :leave)
  catch
    :exit, {:noproc, _} -> :ok
    :exit, {:normal, _} -> :ok
  end

  defp cast(session, message), do: GenServer.cast(session, message)

  # -- lifecycle ---------------------------------------------------------------

  @impl true
  def init(opts) do
    # MobWebrtc.Audio and MobWebrtc.Video link to the process that starts
    # them: a media crash ends that media, not the session.
    Process.flag(:trap_exit, true)
    :timer.send_interval(@stats_ms, :stats)
    role = Keyword.fetch!(opts, :role)

    state = %{
      subscribers: %{},
      intent: role,
      signal_url: Keyword.get_lazy(opts, :signal_url, &signal_url/0),
      signal_mod: Keyword.get(opts, :signal, Teleport.Signal.WebSocket),
      audio_mod: Keyword.get(opts, :audio, MobWebrtc.Audio),
      camera_mod: Keyword.get(opts, :camera, Teleport.Camera),
      peer_opts: Keyword.get(opts, :peer_opts, []),
      signal: nil,
      ice_servers: [],
      peer: nil,
      local_track: nil,
      remote_track: nil,
      local_video_track: nil,
      remote_video_track: nil,
      local_sdp: nil,
      remote_described: false,
      pending_candidates: [],
      channel_ref: nil,
      audio: nil,
      # The MobWebrtc.Video decoding the other phone's video.
      video: nil,
      status: if(role == :host, do: :creating, else: :connecting),
      role: nil,
      code: Keyword.get(opts, :code),
      join_url: nil,
      signaling: :connecting,
      channel: :closed,
      my_name: Keyword.get(opts, :name, ""),
      peer_name: nil,
      safety_words: nil,
      route: nil,
      messages: [],
      call: :idle,
      call_started_at: nil,
      mic: :unknown,
      muted: false,
      peer_muted: false,
      audio_summary: nil,
      camera: false,
      facing: :front,
      camera_access: :unknown,
      remote_camera: false,
      # What went to send_h264 since the camera started.
      video_sent: %{frames: 0, keyframes: 0, bytes: 0},
      video_summary: nil,
      notice: nil,
      error: nil,
      # A {step, %Task{}} while signaling is being set up.
      setup: nil,
      # The safety words of the current peer connection were confirmed.
      verified: false,
      # Counts the peer connections: the identity a confirmation names.
      connection: 0,
      # Messages from a signaling process that reported before its connect
      # task did (the welcome is sent the moment the socket opens).
      early_signals: []
    }

    # A call ends when the app leaves the foreground (no background audio).
    if device = Keyword.get(opts, :device, Mob.Device), do: device.subscribe([:app])

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  # Room creation and the WebSocket connect can each take seconds (10 s
  # timeouts): they run in a task, so subscribe/snapshot/leave are answered
  # at once and a screen mounting on a slow network shows progress.
  def handle_continue(:connect, %{intent: :host} = state),
    do:
      {:noreply,
       run_setup(state, :create_room, fn -> state.signal_mod.create_room(state.signal_url) end)}

  def handle_continue(:connect, %{intent: :guest} = state), do: {:noreply, start_connect(state)}

  defp start_connect(state) do
    %{signal_mod: signal_mod, signal_url: url, code: code} = state
    session = self()
    run_setup(state, :connect, fn -> signal_mod.connect(url, code, session) end)
  end

  defp run_setup(state, step, fun), do: %{state | setup: {step, Task.async(fun)}}

  defp setup_done(:create_room, {:ok, %{code: code, join_url: join_url}}, state) do
    state
    |> Map.merge(%{code: code, join_url: join_url, status: :connecting})
    |> notify()
    |> start_connect()
  end

  defp setup_done(:create_room, {:error, reason}, state),
    do: fail(state, "Couldn't create an invite (#{describe(reason)})")

  # The buffered messages are applied here, in arrival order, before any
  # message still queued behind this result (a peer_joined right after the
  # welcome would otherwise be handled first, with no role yet).
  defp setup_done(:connect, {:ok, signal}, state) do
    Process.monitor(signal)
    early = for {^signal, message} <- Enum.reverse(state.early_signals), do: message
    state = notify(%{state | signal: signal, signaling: :connected, early_signals: []})
    Enum.reduce(early, state, &signal_message/2)
  end

  defp setup_done(:connect, {:error, :not_found}, state),
    do:
      fail(
        %{state | signaling: :closed},
        "No invite with code #{state.code}. It may have expired."
      )

  defp setup_done(:connect, {:error, :room_full}, state),
    do:
      fail(%{state | signaling: :closed}, "Invite #{state.code} is already in use by two phones.")

  defp setup_done(:connect, {:error, :rate_limited}, state),
    do: fail(%{state | signaling: :closed}, "Too many attempts. Wait a minute and try again.")

  defp setup_done(:connect, {:error, reason}, state),
    do: fail(%{state | signaling: :closed}, "Couldn't reach Teleport (#{describe(reason)})")

  # -- calls and casts ---------------------------------------------------------

  @impl true
  def handle_call({:subscribe, pid}, _from, state) do
    state =
      if Map.has_key?(state.subscribers, pid),
        do: state,
        else: put_in(state.subscribers[pid], Process.monitor(pid))

    {:reply, public(state), state}
  end

  def handle_call(:snapshot, _from, state), do: {:reply, public(state), state}

  def handle_call(:leave, _from, state) do
    tell(state, :bye)
    if state.signal, do: say(state, :bye)
    state = state |> teardown() |> Map.put(:status, :ended) |> notify()
    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_cast({:send_chat, text}, state) do
    case String.trim(text) do
      "" -> {:noreply, state}
      text -> {:noreply, send_chat_message(state, String.slice(text, 0, Wire.max_text()))}
    end
  end

  def handle_cast({:call, action}, state), do: {:noreply, local_call(action, state)}

  def handle_cast({:mic, result}, state),
    do: {:noreply, %{state | mic: result} |> maybe_start_audio() |> notify()}

  def handle_cast({:muted, muted}, state) do
    if state.audio, do: :ok = state.audio_mod.set_muted(state.audio, muted)
    tell(state, {:media, muted, state.camera})
    {:noreply, notify(%{state | muted: muted})}
  end

  def handle_cast({:camera_access, result}, state),
    do: {:noreply, notify(%{state | camera_access: result})}

  def handle_cast({:camera, true}, state), do: {:noreply, state |> start_camera() |> notify()}

  def handle_cast({:camera, false}, %{camera: true} = state),
    do: {:noreply, state |> stop_camera() |> tell_media() |> notify()}

  def handle_cast({:camera, false}, state), do: {:noreply, state}

  def handle_cast(:flip_camera, state) do
    facing = if state.facing == :front, do: :back, else: :front

    case state.camera && state.camera_mod.set_video_facing(facing) do
      {:error, reason} ->
        {:noreply, notify(%{state | error: "Couldn't switch cameras (#{describe(reason)})"})}

      _ok_or_off ->
        {:noreply, notify(%{state | facing: facing})}
    end
  end

  def handle_cast(:clear_notice, state), do: {:noreply, notify(%{state | notice: nil})}

  def handle_cast(
        {:verify, connection},
        %{status: :connected, safety_words: [_ | _], connection: connection} = state
      ),
      do: {:noreply, notify(%{state | verified: true})}

  def handle_cast({:verify, _stale}, state), do: {:noreply, state}

  # -- messages ----------------------------------------------------------------

  @impl true
  def handle_info({:teleport_signal, signal, message}, %{signal: signal} = state),
    do: {:noreply, signal_message(message, state)}

  def handle_info({:mob_webrtc, peer, event}, %{peer: peer} = state),
    do: {:noreply, peer_event(event, state)}

  def handle_info({:mob_webrtc, _stale_peer, _event}, state), do: {:noreply, state}

  def handle_info({:teleport_signal, signal, message}, %{setup: {:connect, _task}} = state),
    do: {:noreply, %{state | early_signals: [{signal, message} | state.early_signals]}}

  def handle_info(:route, %{peer: peer, status: status} = state)
      when peer != nil and status in [:connected, :reconnecting] do
    Process.send_after(self(), :route, @route_ms)

    case Route.from_stats(MobWebrtc.get_stats(peer)) do
      nil -> {:noreply, state}
      same when same == state.route -> {:noreply, state}
      route -> {:noreply, notify(%{state | route: route})}
    end
  end

  def handle_info(:route, state), do: {:noreply, state}

  def handle_info(:stats, state) do
    updated = state |> put_audio_summary() |> put_video_summary()

    if public(updated) == public(state),
      do: {:noreply, updated},
      else: {:noreply, notify(updated)}
  end

  def handle_info(
        {:camera, :video_frame, %{bytes: bytes, timestamp_ms: timestamp} = frame},
        %{camera: true, peer: peer} = state
      )
      when peer != nil do
    MobWebrtc.send_h264(peer, state.local_video_track, bytes, timestamp)
    %{frames: frames, keyframes: keyframes, bytes: sent} = state.video_sent

    sent = %{
      frames: frames + 1,
      keyframes: keyframes + if(frame[:keyframe], do: 1, else: 0),
      bytes: sent + byte_size(bytes)
    }

    {:noreply, %{state | video_sent: sent}}
  end

  def handle_info({:camera, :video_error, reason}, %{camera: true} = state) do
    Logger.warning("[teleport] camera stopped: #{inspect(reason)}")
    state = state |> stop_camera() |> tell_media()

    state =
      if reason == :permission_denied,
        do: %{state | camera_access: :denied},
        else: %{state | error: "The camera stopped (#{describe(reason)})"}

    {:noreply, notify(state)}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state)
      when is_map_key(state.subscribers, pid) and :erlang.map_get(pid, state.subscribers) == ref,
      do: {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}

  def handle_info({:DOWN, _ref, :process, signal, reason}, %{signal: signal} = state),
    do: {:noreply, signaling_closed(state, reason)}

  def handle_info({:DOWN, _ref, :process, peer, reason}, %{peer: peer} = state) do
    Logger.warning("[teleport] peer stopped: #{inspect(reason)}")
    {:noreply, fail(%{state | peer: nil}, "The connection to their phone stopped")}
  end

  def handle_info({ref, result}, %{setup: {step, %Task{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, setup_done(step, result, %{state | setup: nil})}
  end

  def handle_info(
        {:DOWN, ref, :process, _task, reason},
        %{setup: {_step, %Task{ref: ref}}} = state
      ) do
    Logger.warning("[teleport] signaling setup crashed: #{inspect(reason)}")
    {:noreply, fail(%{state | setup: nil, signaling: :closed}, "Couldn't reach Teleport")}
  end

  # Foreground only (no background audio, no CallKit): a call ends when the
  # app leaves the screen; chat and the connection stay.
  def handle_info({:mob_device, :did_enter_background}, %{call: call} = state)
      when call != :idle do
    tell(state, {:call, :end})

    {:noreply,
     state
     |> end_call_state()
     |> Map.put(:notice, "Call ended when Teleport left the screen")
     |> notify()}
  end

  def handle_info({:EXIT, audio, reason}, %{audio: audio} = state) do
    Logger.warning("[teleport] audio stopped: #{inspect(reason)}")
    {:noreply, notify(%{state | audio: nil, error: "Audio stopped (#{describe(reason)})"})}
  end

  # It stops by itself, normally, when the peer it decodes from does.
  def handle_info({:EXIT, video, reason}, %{video: video} = state) do
    if reason != :normal, do: Logger.warning("[teleport] video stopped: #{inspect(reason)}")
    {:noreply, %{state | video: nil}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    teardown(state)
    :ok
  end

  # -- signaling ---------------------------------------------------------------

  defp signal_message({:welcome, role, peer_present, ice_servers}, state) do
    state = %{state | role: role, ice_servers: ice_servers}

    cond do
      role == :host and peer_present -> offer(state)
      role == :host -> notify(%{state | status: :waiting})
      true -> notify(%{state | status: :negotiating})
    end
  end

  defp signal_message(:peer_joined, %{role: :host} = state), do: offer(state)
  defp signal_message(:peer_joined, state), do: state

  defp signal_message({:peer_left, _reason}, %{status: status} = state)
       when status in [:ended, :failed],
       do: state

  # Their signaling dropped, not their call: the phones don't need the
  # server once connected, so an established connection carries on. A real
  # departure arrives as reason :bye, or as `bye` on the channel.
  defp signal_message({:peer_left, :disconnected}, %{status: status} = state)
       when status in [:connected, :reconnecting],
       do: state

  defp signal_message({:peer_left, _reason}, state), do: peer_left(state)

  defp signal_message({:signal, %{"kind" => "offer", "description" => offer}}, state),
    do: answer(state, offer)

  defp signal_message({:signal, %{"kind" => "answer", "description" => answer}}, state) do
    case state.peer && MobWebrtc.set_remote_description(state.peer, answer) do
      :ok ->
        %{state | remote_described: true}
        |> put_safety_words(answer)
        |> flush_candidates()
        |> notify()

      nil ->
        state

      {:error, reason} ->
        fail(state, "The other phone's answer didn't apply (#{describe(reason)})")
    end
  end

  defp signal_message({:signal, %{"kind" => "candidate", "candidate" => candidate}}, state) do
    if state.peer && state.remote_described,
      do: add_candidate(state, candidate),
      else: %{state | pending_candidates: [candidate | state.pending_candidates]}
  end

  defp signal_message({:closed, reason}, state), do: signaling_closed(state, reason)

  defp signal_message({:error, reason}, state) do
    Logger.warning("[teleport] server rejected a message: #{reason}")
    state
  end

  defp signal_message(:pong, state), do: state

  defp signal_message(message, state) do
    Logger.warning("[teleport] unexpected signaling message: #{inspect(message)}")
    state
  end

  # Once connected the phones don't need the server; only a pairing still
  # being set up fails without it.
  defp signaling_closed(%{signaling: :closed} = state, _reason), do: state

  defp signaling_closed(state, reason) do
    state = %{state | signal: nil, signaling: :closed}

    if state.status in [:connected, :reconnecting, :peer_left, :ended, :failed],
      do: notify(state),
      else: fail(state, "Lost the connection to Teleport (#{describe(reason)})")
  end

  defp say(state, message) do
    case state.signal_mod.send_message(state.signal, message) do
      :ok -> :ok
      {:error, reason} -> Logger.warning("[teleport] signal send failed: #{inspect(reason)}")
    end
  end

  # -- negotiation -------------------------------------------------------------

  defp offer(state) do
    state = close_peer(state)

    with {:ok, peer} <- start_peer(state),
         {:ok, track} <- MobWebrtc.add_track(peer, :audio),
         {:ok, video_track} <- MobWebrtc.add_track(peer, :video),
         {:ok, ref} <- MobWebrtc.create_data_channel(peer, @channel),
         {:ok, offer} <- MobWebrtc.create_offer(peer),
         :ok <- MobWebrtc.set_local_description(peer, offer) do
      say(state, {:signal, Message.offer(offer)})

      notify(%{
        state
        | peer: peer,
          local_track: track,
          local_video_track: video_track,
          local_sdp: offer["sdp"],
          channel_ref: ref,
          channel: :connecting,
          status: :negotiating,
          connection: state.connection + 1
      })
    else
      {:error, reason} -> fail(state, "Couldn't start the connection (#{describe(reason)})")
    end
  end

  # A new offer (the host came back) replaces whatever peer this side had.
  defp answer(state, offer) do
    state = close_peer(state)

    with {:ok, peer} <- start_peer(state),
         :ok <- MobWebrtc.set_remote_description(peer, offer),
         {:ok, track} <- MobWebrtc.add_track(peer, :audio),
         {:ok, video_track} <- MobWebrtc.add_track(peer, :video),
         {:ok, answer} <- MobWebrtc.create_answer(peer),
         :ok <- MobWebrtc.set_local_description(peer, answer) do
      say(state, {:signal, Message.answer(answer)})

      %{
        state
        | peer: peer,
          local_track: track,
          local_video_track: video_track,
          local_sdp: answer["sdp"],
          remote_described: true,
          status: :negotiating,
          connection: state.connection + 1
      }
      |> put_safety_words(offer)
      |> flush_candidates()
      |> notify()
    else
      {:error, reason} -> fail(state, "Couldn't answer the other phone (#{describe(reason)})")
    end
  end

  defp put_safety_words(state, %{"sdp" => remote_sdp}) do
    case SafetyWords.from_sdp(state.local_sdp || "", remote_sdp) do
      {:ok, words} ->
        %{state | safety_words: words}

      :error ->
        Logger.warning("[teleport] no DTLS fingerprint in the SDP: no safety words")
        %{state | safety_words: nil}
    end
  end

  defp start_peer(state) do
    opts =
      [owner: self(), ice_servers: state.ice_servers, video_codec: :h264] ++ state.peer_opts

    with {:ok, peer} <- MobWebrtc.start_peer(opts) do
      Process.monitor(peer)
      {:ok, peer}
    end
  end

  defp flush_candidates(state) do
    state.pending_candidates
    |> Enum.reverse()
    |> Enum.reduce(%{state | pending_candidates: []}, &add_candidate(&2, &1))
  end

  defp add_candidate(state, candidate) do
    case MobWebrtc.add_ice_candidate(state.peer, candidate) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("[teleport] remote candidate refused: #{inspect(reason)}")
    end

    state
  end

  # -- peer events -------------------------------------------------------------

  defp peer_event({:ice_candidate, candidate}, state) do
    if state.signal, do: say(state, {:signal, Message.candidate(candidate)})
    state
  end

  defp peer_event({:connection_state, :connected}, state) do
    send(self(), :route)

    %{state | status: :connected, error: nil}
    |> maybe_start_audio()
    |> maybe_start_video()
    |> notify()
  end

  defp peer_event({:connection_state, :disconnected}, %{status: :connected} = state),
    do: notify(%{state | status: :reconnecting})

  defp peer_event({:connection_state, :failed}, state),
    do: state |> close_peer() |> fail("The connection to the other phone failed")

  defp peer_event({:connection_state, _other}, state), do: state

  defp peer_event({:track, %{id: id, kind: :audio}}, state),
    do: %{state | remote_track: id} |> maybe_start_audio() |> notify()

  defp peer_event({:track, %{id: id, kind: :video}}, state),
    do: %{state | remote_video_track: id} |> maybe_start_video() |> notify()

  # The other phone's decoder lost its place (it joined mid-stream, or a
  # frame didn't arrive): the encoder's next frame is a keyframe.
  defp peer_event({:keyframe_request, track}, %{local_video_track: track, camera: true} = state) do
    state.camera_mod.request_keyframe()
    state
  end

  defp peer_event({:data_channel, %{ref: ref, label: @channel}}, state),
    do: notify(%{state | channel_ref: ref, channel: :connecting})

  defp peer_event({:data_channel_state, ref, :open}, %{channel_ref: ref} = state) do
    tell(%{state | channel: :open}, {:hello, state.my_name, @app_version})
    notify(%{state | channel: :open})
  end

  # The call's controls travel on this channel: without it neither side
  # could end the call, so it ends here.
  defp peer_event({:data_channel_state, ref, channel}, %{channel_ref: ref} = state)
       when channel in [:closing, :closed] do
    notice = if state.call == :idle, do: state.notice, else: "Call ended: the connection closed"
    notify(%{end_call_state(state) | channel: channel, notice: notice})
  end

  defp peer_event({:data_channel_state, ref, channel}, %{channel_ref: ref} = state),
    do: notify(%{state | channel: channel})

  defp peer_event({:data, ref, data}, %{channel_ref: ref} = state) do
    case Wire.decode(data) do
      {:ok, message} ->
        wire_message(message, state)

      :ignore ->
        state

      {:error, reason} ->
        Logger.warning("[teleport] dropped an unreadable message: #{inspect(reason)}")
        state
    end
  end

  defp peer_event(_event, state), do: state

  # -- the "tp" channel --------------------------------------------------------

  defp wire_message({:hello, name, _app}, state), do: notify(%{state | peer_name: name})

  defp wire_message({:msg, id, text, ts}, state) do
    tell(state, {:ack, id})

    if Enum.any?(state.messages, &(&1.id == id)),
      do: state,
      else:
        notify(%{
          state
          | messages:
              state.messages ++ [%{id: id, text: text, ts: ts, from: :peer, delivered: true}]
        })
  end

  defp wire_message({:ack, id}, state) do
    messages =
      Enum.map(state.messages, fn
        %{id: ^id, from: :me} = message -> %{message | delivered: true}
        message -> message
      end)

    notify(%{state | messages: messages})
  end

  defp wire_message({:call, action}, state), do: remote_call(action, state)

  # A camera only counts in a call: a message that raced the call's end
  # doesn't leave their camera on.
  defp wire_message({:media, muted, camera}, state),
    do: notify(%{state | peer_muted: muted, remote_camera: camera and state.call == :active})

  defp wire_message(:bye, state), do: peer_left(state)

  defp tell(%{channel: :open, peer: peer, channel_ref: ref}, message) when peer != nil,
    do: MobWebrtc.send_data(peer, ref, Wire.encode(message))

  defp tell(_state, _message), do: {:error, :not_open}

  defp send_chat_message(%{verified: false} = state, _text),
    do: notify(%{state | error: "Confirm the safety words before sending messages"})

  defp send_chat_message(%{channel: :open} = state, text) do
    message = %{
      id: uuid(),
      text: text,
      ts: System.os_time(:millisecond),
      from: :me,
      delivered: false
    }

    case tell(state, {:msg, message.id, text, message.ts}) do
      :ok -> notify(%{state | messages: state.messages ++ [message]})
      {:error, reason} -> notify(%{state | error: "Message not sent (#{describe(reason)})"})
    end
  end

  defp send_chat_message(state, _text),
    do: notify(%{state | error: "Messages can be sent once you're connected"})

  # RFC 4122 version 4.
  defp uuid do
    <<a::32, b::16, _::4, c::12, _::2, d::14, e::48>> = :crypto.strong_rand_bytes(16)

    "~8.16.0b-~4.16.0b-4~3.16.0b-~4.16.0b-~12.16.0b"
    |> :io_lib.format([a, b, c, 0x8000 + d, e])
    |> IO.iodata_to_binary()
  end

  defp peer_left(state) do
    state
    |> close_peer()
    |> Map.merge(%{status: :peer_left, call: :idle, call_started_at: nil, peer_muted: false})
    |> notify()
  end

  # -- voice calls -------------------------------------------------------------

  defp local_call(:start_voice, %{call: :idle, channel: :open, verified: true} = state) do
    tell(state, {:call, :start_voice})
    notify(%{state | call: :outgoing, muted: false})
  end

  defp local_call(:accept, %{call: :incoming, verified: true} = state) do
    tell(state, {:call, :accept})
    state |> activate_call() |> notify()
  end

  defp local_call(:decline, %{call: :incoming} = state) do
    tell(state, {:call, :decline})
    notify(%{state | call: :idle})
  end

  defp local_call(:end, %{call: call} = state) when call in [:outgoing, :active] do
    tell(state, {:call, :end})
    state |> end_call_state() |> notify()
  end

  defp local_call(action, state) do
    Logger.debug("[teleport] call #{action} ignored in #{state.call}")
    state
  end

  # Until the words are confirmed nobody gets a call through.
  defp remote_call(:start_voice, %{call: :idle, verified: false} = state) do
    tell(state, {:call, :decline})
    state
  end

  defp remote_call(:start_voice, %{call: :idle} = state),
    do: notify(%{state | call: :incoming, muted: false})

  # Both rang at once: each takes the other's ring as the answer.
  defp remote_call(:start_voice, %{call: :outgoing} = state) do
    tell(state, {:call, :accept})
    state |> activate_call() |> notify()
  end

  defp remote_call(:accept, %{call: :outgoing} = state), do: state |> activate_call() |> notify()

  defp remote_call(:decline, %{call: :outgoing} = state) do
    name = state.peer_name || "They"
    notify(%{state | call: :idle, notice: "#{name} declined the call"})
  end

  defp remote_call(:end, %{call: call} = state) when call in [:incoming, :active, :outgoing],
    do: state |> end_call_state() |> notify()

  defp remote_call(action, state) do
    Logger.debug("[teleport] remote call #{action} ignored in #{state.call}")
    state
  end

  defp activate_call(state) do
    %{state | call: :active, call_started_at: System.os_time(:millisecond)}
    |> maybe_start_audio()
    |> maybe_start_video()
  end

  defp end_call_state(state) do
    state
    |> stop_audio()
    |> stop_camera()
    |> stop_video()
    |> Map.merge(%{
      call: :idle,
      call_started_at: nil,
      muted: false,
      peer_muted: false,
      remote_camera: false,
      video_summary: nil
    })
  end

  # -- audio -------------------------------------------------------------------

  defp maybe_start_audio(
         %{call: :active, status: :connected, audio: nil, remote_track: remote, mic: mic} = state
       )
       when remote != nil and mic != :unknown do
    opts =
      if mic == :granted,
        do: [send_track: state.local_track, source: :mic, muted: state.muted],
        else: []

    case state.audio_mod.start_link([peer: state.peer, receive_track: remote] ++ opts) do
      {:ok, audio} ->
        %{state | audio: audio}

      {:error, reason} ->
        Logger.warning("[teleport] audio can't start: #{inspect(reason)}")
        %{state | error: "Audio didn't start (#{describe(reason)})"}
    end
  end

  defp maybe_start_audio(state), do: state

  defp stop_audio(%{audio: nil} = state), do: state

  defp stop_audio(state) do
    Process.unlink(state.audio)
    stop_process(state.audio, &GenServer.stop/1)
    %{state | audio: nil, audio_summary: nil}
  end

  # Either may already have stopped on its own (a crash, the peer's owner
  # check); stopping it again is not an error.
  defp stop_process(pid, stop) do
    stop.(pid)
  catch
    :exit, {reason, _call} when reason in [:noproc, :normal] -> :ok
  end

  defp audio_summary(stats) do
    %{
      sent: stats[:rtp_sent],
      received: stats[:rtp_received],
      decoded: stats[:decoded_packets],
      played_ms: div(stats[:played_frames] || 0, 48),
      underruns: stats[:underruns],
      playout_ms: stats[:playout_ms],
      jitter_ms: stats[:jitter_ms],
      muted: stats[:muted]
    }
  end

  defp put_audio_summary(%{audio: nil} = state), do: state

  defp put_audio_summary(state) do
    case state.audio_mod.stats(state.audio) do
      %{} = stats ->
        %{state | audio_summary: audio_summary(stats)}

      {:error, reason} ->
        Logger.warning("[teleport] audio stats unavailable: #{inspect(reason)}")
        state
    end
  end

  # -- video -------------------------------------------------------------------

  defp start_camera(
         %{
           call: :active,
           status: :connected,
           camera: false,
           camera_access: :granted,
           local_video_track: track
         } = state
       )
       when track != nil do
    case state.camera_mod.start_video_stream([facing: state.facing] ++ @video_stream) do
      :ok ->
        tell_media(%{state | camera: true, video_sent: %{frames: 0, keyframes: 0, bytes: 0}})

      {:error, :permission_denied} ->
        %{state | camera_access: :denied}

      {:error, reason} ->
        Logger.warning("[teleport] camera can't start: #{inspect(reason)}")
        %{state | error: "The camera didn't start (#{describe(reason)})"}
    end
  end

  defp start_camera(state) do
    Logger.debug("[teleport] camera not started: call #{state.call}, #{state.camera_access}")
    state
  end

  defp stop_camera(%{camera: false} = state), do: state

  # No frame follows once the stop returns, `{:error, :stopping}` (an
  # Android teardown over 5 s) included. What the stream sent before is
  # still in the mailbox: it goes now, so a stream started next (another
  # camera, after a flip) never sends the old one's frames, nor stops on
  # its error.
  defp stop_camera(state) do
    case state.camera_mod.stop_video_stream() do
      :ok ->
        :ok

      {:error, :stopping} ->
        Logger.warning("[teleport] camera still stopping (teardown over 5 s); its frames ended")
    end

    drain_camera_messages()
    %{state | camera: false}
  end

  defp drain_camera_messages do
    receive do
      {:camera, kind, _payload} when kind in [:video_frame, :video_error] ->
        drain_camera_messages()
    after
      0 -> :ok
    end
  end

  defp tell_media(state) do
    tell(state, {:media, state.muted, state.camera})
    state
  end

  defp maybe_start_video(
         %{call: :active, status: :connected, video: nil, remote_video_track: track} = state
       )
       when track != nil do
    case MobWebrtc.Video.start_link(peer: state.peer, track: track, view: @remote_view) do
      {:ok, video} ->
        %{state | video: video}

      {:error, reason} ->
        Logger.warning("[teleport] video can't start: #{inspect(reason)}")
        %{state | error: "Their video didn't start (#{describe(reason)})"}
    end
  end

  defp maybe_start_video(state), do: state

  defp stop_video(%{video: nil} = state), do: state

  defp stop_video(state) do
    Process.unlink(state.video)
    stop_process(state.video, &GenServer.stop/1)
    %{state | video: nil}
  end

  defp put_video_summary(%{camera: false, video: nil} = state), do: state

  # `sent` counts the frames handed to send_h264; `encoder` is the camera's
  # own readback, `decoder` the VideoView's (frames in, decoded, dropped).
  defp put_video_summary(state) do
    decoder =
      case state.video && decoder_stats(state.video) do
        %{} = stats -> stats
        _none -> nil
      end

    summary = %{
      sent: state.video_sent,
      encoder: if(state.camera, do: state.camera_mod.video_stats()),
      decoder: decoder
    }

    %{state | video_summary: summary}
  end

  # The decoder stops by itself when its peer does; until its exit arrives
  # here it can be gone already.
  defp decoder_stats(video) do
    MobWebrtc.Video.stats(video)
  catch
    :exit, _reason -> nil
  end

  # -- teardown ----------------------------------------------------------------

  # Every way a connection ends or is replaced comes through here: its
  # call ends, and its safety words no longer vouch for whoever is next.
  # The peer may already be gone (it crashed), which changes nothing else.
  defp close_peer(state) do
    state = end_call_state(state)
    if state.peer, do: stop_process(state.peer, &MobWebrtc.close/1)

    %{
      state
      | peer: nil,
        local_track: nil,
        remote_track: nil,
        local_video_track: nil,
        remote_video_track: nil,
        local_sdp: nil,
        remote_described: false,
        pending_candidates: [],
        channel_ref: nil,
        channel: :closed,
        route: nil,
        safety_words: nil,
        verified: false
    }
  end

  defp teardown(state) do
    if match?({_step, %Task{}}, state.setup),
      do: Task.shutdown(elem(state.setup, 1), :brutal_kill)

    state = close_peer(%{state | setup: nil})
    if state.signal, do: state.signal_mod.close(state.signal)
    %{state | signal: nil, signaling: :closed}
  end

  # The one terminal path: whatever failed, nothing of the call survives it.
  defp fail(state, message) do
    Logger.warning("[teleport] session failed: #{message}")
    notify(%{close_peer(state) | status: :failed, error: message})
  end

  defp notify(state) do
    snapshot = public(state)
    for pid <- Map.keys(state.subscribers), do: send(pid, {:teleport_session, self(), snapshot})
    state
  end

  @public [
    :status,
    :role,
    :code,
    :join_url,
    :signaling,
    :channel,
    :my_name,
    :peer_name,
    :safety_words,
    :route,
    :messages,
    :call,
    :call_started_at,
    :mic,
    :muted,
    :peer_muted,
    :camera,
    :facing,
    :camera_access,
    :remote_camera,
    :notice,
    :error,
    :verified,
    :connection
  ]

  defp public(state) do
    state
    |> Map.take(@public)
    |> Map.merge(%{audio: state.audio_summary, video: state.video_summary})
  end

  defp describe(reason) when is_atom(reason),
    do: reason |> to_string() |> String.replace("_", " ")

  defp describe({:http_status, status}), do: "HTTP #{status}"
  defp describe(reason), do: inspect(reason)

  defp signal_url, do: Application.fetch_env!(:teleport, :signal_url)
end
