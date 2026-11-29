defmodule Teleport.TestSession do
  @moduledoc """
  Drives a `Teleport.Session` on the host with the fakes: the test process
  plays the signaling server (`Teleport.FakeSignal`) and the other phone
  (events injected into the `MobWebrtc.Engine.Fake` peer).
  """

  import ExUnit.Assertions

  alias MobWebrtc.Engine.Fake
  alias Teleport.{FakeAudio, FakeCamera, FakeSignal, FingerprintEngine, Session, Wire}

  @remote_fp "sha-256 " <> Enum.map_join(1..32, ":", fn _ -> "AB" end)

  def remote_fingerprint, do: @remote_fp

  def offer,
    do: %{"type" => "offer", "sdp" => "v=0 remote offer\r\na=fingerprint:#{@remote_fp}\r\n"}

  def answer,
    do: %{"type" => "answer", "sdp" => "v=0 remote answer\r\na=fingerprint:#{@remote_fp}\r\n"}

  def stun, do: [%{urls: ["stun:stun.cloudflare.com:3478"]}]

  @doc "Starts a session with the fakes; `{session, signal, code}` once it connected to signaling."
  def start(role, opts \\ []) do
    defaults = [
      role: role,
      name: "Ana",
      signal: FakeSignal,
      signal_url: FakeSignal.url(self()),
      audio: FakeAudio,
      camera: FakeCamera,
      peer_opts: [engine: FingerprintEngine],
      name_as: nil,
      device: nil
    ]

    {:ok, session} = Session.start(Keyword.merge(defaults, opts))

    ExUnit.Callbacks.on_exit(fn ->
      if Process.alive?(session), do: Process.exit(session, :kill)
    end)

    {:ok, _snapshot} = Session.subscribe(session)
    assert_receive {:fake_signal, signal, {:connected, code}}
    {session, signal, code}
  end

  @doc """
  A host session through to an open channel, the other phone's hello and
  confirmed safety words (`verify: false` stops before the confirmation).
  """
  def connected_host(opts \\ []) do
    {verify, opts} = Keyword.pop(opts, :verify, true)
    {session, signal, "K7Q2MX"} = start(:host, opts)
    FakeSignal.push(signal, {:welcome, :host, false, stun()})
    FakeSignal.push(signal, :peer_joined)
    assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}
    FakeSignal.push(signal, {:signal, %{"kind" => "answer", "description" => answer()}})
    await(session, &(&1.status == :connected and &1.channel == :open))
    from_peer(session, {:hello, "Maya R.", "0.1.0"})
    await(session, &(&1.peer_name == "Maya R."))

    if verify do
      Session.verify(session, Session.snapshot(session).connection)
      await(session, & &1.verified)
    end

    {session, signal}
  end

  @doc "Polls the session's snapshot until `check` holds (1 s at most)."
  def await(session, check, tries \\ 100) do
    snapshot = Session.snapshot(session)

    cond do
      check.(snapshot) ->
        snapshot

      tries == 0 ->
        flunk("session never got there: #{inspect(snapshot, pretty: true)}")

      true ->
        Process.sleep(10)
        await(session, check, tries - 1)
    end
  end

  def peer(session), do: :sys.get_state(session).peer
  def channel(session), do: :sys.get_state(session).channel_ref

  @doc "A `tp` message from the other phone."
  def from_peer(session, message),
    do: Fake.emit(peer(session), {:data, channel(session), Wire.encode(message)})

  @doc "What this phone sent on the `tp` channel, oldest first."
  def sent_on_channel(session) do
    stats = MobWebrtc.get_stats(peer(session))

    for {:string, data} <- Map.get(stats.data_sent, channel(session), []) do
      {:ok, message} = Wire.decode(data)
      message
    end
  end
end
