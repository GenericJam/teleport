defmodule Teleport.SessionTest do
  # async: false: Teleport.FakeAudio registers one name, like MobWebrtc.Audio.
  use ExUnit.Case, async: false

  import Teleport.TestSession

  alias MobWebrtc.Engine.Fake

  alias Teleport.{
    FakeAudio,
    FakeCamera,
    FakeSignal,
    FingerprintEngine,
    SafetyWords,
    Session,
    TestSession,
    Wire
  }

  @remote_fp TestSession.remote_fingerprint()
  @offer TestSession.offer()
  @answer TestSession.answer()
  @stun TestSession.stun()

  defmodule RecordingDevice do
    @moduledoc false
    # Stands in for Mob.Device: tells whoever started the session.
    def subscribe(topics) do
      [starter | _] = Process.get(:"$ancestors")
      send(starter, {:device_subscribed, self(), topics})
      :ok
    end
  end

  defp sent_signals do
    receive do
      {:fake_signal, _signal, {:sent, message}} -> [message | sent_signals()]
    after
      50 -> []
    end
  end

  describe "host" do
    test "creates a room, waits, offers on peer_joined and connects" do
      {session, signal, code} = start(:host)
      assert code == "K7Q2MX"

      assert %{status: :connecting, code: "K7Q2MX", join_url: "https://teleport.test/j/K7Q2MX"} =
               Session.snapshot(session)

      FakeSignal.push(signal, {:welcome, :host, false, @stun})
      assert %{status: :waiting, role: :host} = Session.snapshot(session)

      FakeSignal.push(signal, :peer_joined)

      assert_receive {:fake_signal, ^signal,
                      {:sent, {:signal, %{"kind" => "offer", "description" => offer}}}}

      assert offer["sdp"] =~ "m=audio"
      assert %{status: :negotiating} = Session.snapshot(session)

      # Candidates before the answer wait for it.
      FakeSignal.push(
        signal,
        {:signal,
         %{
           "kind" => "candidate",
           "candidate" => %{"candidate" => "c1", "sdpMid" => "0", "sdpMLineIndex" => 0}
         }}
      )

      assert [_] = :sys.get_state(session).pending_candidates

      FakeSignal.push(signal, {:signal, %{"kind" => "answer", "description" => @answer}})
      snapshot = await(session, &(&1.status == :connected and &1.channel == :open))

      assert :sys.get_state(session).pending_candidates == []
      assert MobWebrtc.get_stats(peer(session)).remote_candidates == 1

      local_fp = FingerprintEngine.fingerprint(:sys.get_state(peer(session)).pc)
      assert snapshot.safety_words == SafetyWords.words(local_fp, @remote_fp)
      assert [{:hello, "Ana", _version}] = sent_on_channel(session)
    end

    test "offers at once when its welcome says the guest is still there" do
      {session, signal, _code} = start(:host)
      FakeSignal.push(signal, {:welcome, :host, true, @stun})
      assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}
      assert %{status: :negotiating} = Session.snapshot(session)
    end

    test "trickles its own candidates through signaling" do
      {session, signal} = connected_host()

      candidate = %{
        "candidate" => "candidate:1 1 UDP 1 10.0.0.2 5000 typ host",
        "sdpMid" => "0",
        "sdpMLineIndex" => 0
      }

      Fake.emit(peer(session), {:ice_candidate, candidate})

      assert_receive {:fake_signal, ^signal,
                      {:sent, {:signal, %{"kind" => "candidate", "candidate" => ^candidate}}}}
    end
  end

  describe "guest" do
    test "answers the offer, learns the channel and sends hello" do
      {session, signal, code} = start(:guest, code: "K7Q2MX")
      assert code == "K7Q2MX"

      FakeSignal.push(signal, {:welcome, :guest, true, @stun})
      assert %{status: :negotiating, role: :guest} = Session.snapshot(session)

      FakeSignal.push(signal, {:signal, %{"kind" => "offer", "description" => @offer}})

      assert_receive {:fake_signal, ^signal,
                      {:sent, {:signal, %{"kind" => "answer", "description" => answer}}}}

      assert answer["type"] == "answer"

      assert %{status: :connected, safety_words: [_, _, _, _]} =
               await(session, &(&1.status == :connected))

      ref = make_ref()
      Fake.emit(peer(session), {:data_channel, %{ref: ref, label: "tp"}})
      Fake.emit(peer(session), {:data_channel_state, ref, :open})
      await(session, &(&1.channel == :open))
      assert [{:hello, "Ana", _}] = sent_on_channel(session)
    end

    test "a guest never offers, even on peer_joined" do
      {session, signal, _} = start(:guest, code: "K7Q2MX")
      FakeSignal.push(signal, {:welcome, :guest, false, @stun})
      FakeSignal.push(signal, :peer_joined)
      assert %{status: :negotiating} = Session.snapshot(session)
      assert sent_signals() == []
    end

    test "an unknown code fails with a readable error" do
      {:ok, session} =
        Session.start(
          role: :guest,
          code: "ZZZZZZ",
          signal: FakeSignal,
          signal_url: FakeSignal.url(self()),
          name_as: nil,
          device: nil
        )

      assert %{status: :failed, error: "No invite with code ZZZZZZ" <> _} =
               await(session, &(&1.status == :failed))
    end
  end

  describe "chat" do
    test "sends a message, marks it delivered on ack, acks theirs" do
      {session, _signal} = connected_host()

      Session.send_chat(session, "  hello there ")

      [%{id: id, text: "hello there", from: :me, delivered: false}] =
        Session.snapshot(session).messages

      assert {:msg, ^id, "hello there", _ts} = List.last(sent_on_channel(session))

      Fake.emit(peer(session), {:data, channel(session), Wire.encode({:ack, id})})

      assert [%{delivered: true}] =
               await(session, &match?([%{delivered: true}], &1.messages)).messages

      Fake.emit(
        peer(session),
        {:data, channel(session), Wire.encode({:msg, "m2", "hi Ana", 1_700_000_000_000})}
      )

      snapshot = await(session, &match?([_, _], &1.messages))
      assert %{id: "m2", text: "hi Ana", from: :peer} = List.last(snapshot.messages)
      assert {:ack, "m2"} = List.last(sent_on_channel(session))
    end

    test "ignores unknown message types" do
      {session, _signal} = connected_host()
      Fake.emit(peer(session), {:data, channel(session), ~s({"type":"sticker","id":"x"})})
      assert %{messages: [], status: :connected} = Session.snapshot(session)
    end
  end

  describe "voice call" do
    test "rings, starts audio with the mic when accepted, mutes, ends" do
      {session, _signal} = connected_host()
      Fake.emit(peer(session), {:track, %{id: "remote-audio", kind: :audio}})
      Session.set_mic(session, :granted)

      Session.start_call(session)
      assert %{call: :outgoing} = Session.snapshot(session)
      assert {:call, :start_voice} = List.last(sent_on_channel(session))
      assert FakeAudio.state() == nil

      Fake.emit(peer(session), {:data, channel(session), Wire.encode({:call, :accept})})
      assert %{call: :active, call_started_at: started} = await(session, &(&1.call == :active))
      assert is_integer(started)

      %{opts: opts, muted: false} = FakeAudio.state()
      assert opts[:source] == :mic
      assert opts[:receive_track] == "remote-audio"
      assert opts[:send_track] == :sys.get_state(session).local_track

      Session.set_muted(session, true)
      assert %{muted: true} = Session.snapshot(session)
      assert %{muted: true} = FakeAudio.state()
      assert {:media, true, false} = List.last(sent_on_channel(session))

      Fake.emit(peer(session), {:data, channel(session), Wire.encode({:call, :end})})
      assert %{call: :idle, muted: false} = await(session, &(&1.call == :idle))
      assert FakeAudio.state() == nil
    end

    test "the callee sees the ring, accepts and plays without a mic when denied" do
      {session, _signal} = connected_host()
      Fake.emit(peer(session), {:track, %{id: "remote-audio", kind: :audio}})
      Fake.emit(peer(session), {:data, channel(session), Wire.encode({:call, :start_voice})})
      assert %{call: :incoming} = await(session, &(&1.call == :incoming))

      Session.set_mic(session, :denied)
      Session.accept_call(session)
      assert %{call: :active, mic: :denied} = Session.snapshot(session)
      assert {:call, :accept} = List.last(sent_on_channel(session))
      %{opts: opts} = FakeAudio.state()
      refute opts[:source]
      assert opts[:receive_track] == "remote-audio"

      Session.end_call(session)
      assert {:call, :end} = List.last(sent_on_channel(session))
      assert FakeAudio.state() == nil
    end

    test "a declined call goes idle with a notice" do
      {session, _signal} = connected_host()
      Session.start_call(session)
      Fake.emit(peer(session), {:data, channel(session), Wire.encode({:call, :decline})})

      assert %{call: :idle, notice: "Maya R. declined the call"} =
               await(session, &(&1.call == :idle))

      Session.clear_notice(session)
      assert %{notice: nil} = Session.snapshot(session)
    end

    test "the peer's media message shows their mute" do
      {session, _signal} = connected_host()
      Fake.emit(peer(session), {:data, channel(session), Wire.encode({:media, true, false})})
      assert %{peer_muted: true} = await(session, & &1.peer_muted)
    end
  end

  describe "leaving" do
    test "the peer's bye shows they left" do
      {session, _signal} = connected_host()
      Fake.emit(peer(session), {:data, channel(session), Wire.encode(:bye)})
      assert %{status: :peer_left, channel: :closed} = await(session, &(&1.status == :peer_left))
    end

    test "signaling peer_left with reason bye shows they left" do
      {session, signal} = connected_host()
      FakeSignal.push(signal, {:peer_left, :bye})
      assert %{status: :peer_left, call: :idle, verified: false} = Session.snapshot(session)
    end

    test "their signaling dropping alone keeps an established connection" do
      {session, signal} = connected_host()
      FakeSignal.push(signal, {:peer_left, :disconnected})
      assert %{status: :connected, channel: :open, verified: true} = Session.snapshot(session)
    end

    test "their signaling dropping before the phones connected means they left" do
      {session, signal, _} = start(:host)
      FakeSignal.push(signal, {:welcome, :host, false, @stun})
      FakeSignal.push(signal, :peer_joined)
      FakeSignal.push(signal, {:peer_left, :disconnected})
      assert %{status: :peer_left} = Session.snapshot(session)
    end
  end

  describe "a replaced peer" do
    test "must be verified again before chat or calls" do
      {session, signal} = connected_host()
      Session.send_chat(session, "before")
      await(session, &match?([_], &1.messages))

      # The slot was taken by someone else (or the other phone came back).
      FakeSignal.push(signal, {:peer_left, :bye})
      FakeSignal.push(signal, :peer_joined)
      assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}
      assert %{verified: false, safety_words: nil} = Session.snapshot(session)

      FakeSignal.push(signal, {:signal, %{"kind" => "answer", "description" => @answer}})
      snapshot = await(session, &(&1.status == :connected and &1.channel == :open))
      assert %{verified: false, safety_words: [_, _, _, _]} = snapshot

      Session.send_chat(session, "after")

      assert %{messages: [%{text: "before"}], error: "Confirm the safety words" <> _} =
               Session.snapshot(session)

      refute Enum.any?(sent_on_channel(session), &match?({:msg, _, "after", _}, &1))

      Session.start_call(session)
      assert %{call: :idle} = Session.snapshot(session)

      from_peer(session, {:call, :start_voice})
      Process.sleep(50)
      assert %{call: :idle} = Session.snapshot(session)
      assert {:call, :decline} = List.last(sent_on_channel(session))

      Session.verify(session, Session.snapshot(session).connection)
      Session.send_chat(session, "after")
      assert {:msg, _, "after", _} = List.last(sent_on_channel(session))
    end

    test "a confirmation of the connection it replaced is ignored" do
      {session, signal} = connected_host(verify: false)
      %{connection: shown} = Session.snapshot(session)

      FakeSignal.push(signal, {:peer_left, :bye})
      FakeSignal.push(signal, :peer_joined)
      assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}
      FakeSignal.push(signal, {:signal, %{"kind" => "answer", "description" => @answer}})

      %{connection: current} =
        await(session, &(&1.status == :connected and &1.safety_words != nil))

      assert current != shown

      Session.verify(session, shown)
      assert %{verified: false} = Session.snapshot(session)

      Session.verify(session, current)
      assert %{verified: true} = Session.snapshot(session)
    end
  end

  describe "terminal paths" do
    test "the data channel closing ends the call" do
      {session, _signal, video} = active_call()
      Fake.emit(peer(session), {:data_channel_state, channel(session), :closed})

      assert %{call: :idle, channel: :closed, notice: "Call ended" <> _, camera: false} =
               await(session, &(&1.call == :idle))

      assert_media_stopped(video)
    end

    test "a failed connection ends the call and the session" do
      {session, _signal, video} = active_call()
      Fake.emit(peer(session), {:connection_state, :failed})

      assert %{status: :failed, call: :idle, call_started_at: nil, verified: false, camera: false} =
               await(session, &(&1.status == :failed))

      assert_media_stopped(video)
    end

    test "the peer process dying ends the call through the same path" do
      {session, _signal, video} = active_call()
      Process.exit(peer(session), :kill)

      assert %{
               status: :failed,
               call: :idle,
               verified: false,
               channel: :closed,
               safety_words: nil,
               camera: false,
               remote_camera: false
             } = await(session, &(&1.status == :failed))

      assert_media_stopped(video)
    end

    test "going to the background ends the call (foreground only)" do
      {session, _signal, video} = active_call()
      send(session, {:mob_device, :did_enter_background})

      assert %{call: :idle, status: :connected, camera: false} =
               await(session, &(&1.call == :idle))

      assert {:call, :end} = List.last(sent_on_channel(session))
      assert_media_stopped(video)
    end

    test "the peer leaving ends the call" do
      {session, _signal, video} = active_call()
      from_peer(session, :bye)

      assert %{status: :peer_left, call: :idle, camera: false, remote_camera: false} =
               await(session, &(&1.status == :peer_left))

      assert_media_stopped(video)
    end

    test "leaving ends the call" do
      {session, _signal, video} = active_call()
      ref = Process.monitor(session)
      Session.leave(session)
      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
      assert_media_stopped(video)
    end

    test "subscribes to the app's lifecycle, which ends a call in the background" do
      {session, _signal, _code} = start(:host, device: RecordingDevice)
      assert_receive {:device_subscribed, ^session, [:app]}
    end
  end

  describe "video" do
    test "the host offers an H264 video track with the audio" do
      {session, signal, _code} = start(:host)
      FakeSignal.push(signal, {:welcome, :host, false, @stun})
      FakeSignal.push(signal, :peer_joined)

      assert_receive {:fake_signal, ^signal,
                      {:sent, {:signal, %{"kind" => "offer", "description" => offer}}}}

      assert offer["sdp"] =~ "m=audio"
      assert offer["sdp"] =~ "m=video"
      assert FingerprintEngine.engine_opts(peer(session))[:video_codec] == :h264
    end

    test "the guest answers with its own video track, H264 too" do
      {session, signal, _code} = start(:guest, code: "K7Q2MX")
      FakeSignal.push(signal, {:welcome, :guest, true, @stun})
      FakeSignal.push(signal, {:signal, %{"kind" => "offer", "description" => @offer}})

      assert_receive {:fake_signal, ^signal,
                      {:sent, {:signal, %{"kind" => "answer", "description" => answer}}}}

      assert answer["sdp"] =~ "m=video"
      assert :sys.get_state(session).local_video_track
      assert FingerprintEngine.engine_opts(peer(session))[:video_codec] == :h264
    end

    test "the camera on streams each frame as H264 on the video track, and off stops it" do
      {session, _signal, _video} = active_call(false)
      Session.set_camera(session, true)
      assert %{camera: true, facing: :front} = Session.snapshot(session)

      assert %{opts: opts} = FakeCamera.state()
      assert opts == [facing: :front, width: 480, height: 640, fps: 24, bitrate: 800_000]
      assert {:media, false, true} = List.last(sent_on_channel(session))

      # An IDR with its SPS and PPS, as the encoder delivers it.
      frame = <<0, 0, 0, 1, 0x67, 1, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5, 6>>
      FakeCamera.frame(frame, true, 1_000)
      track = :sys.get_state(session).local_video_track
      stats = MobWebrtc.get_stats(peer(session))
      assert [_ | _] = packets = stats.recent_rtp[track]
      assert Enum.all?(packets, &(&1.timestamp == 90_000))
      assert List.last(packets).marker

      send(session, :stats)

      assert %{video: %{sent: %{frames: 1, keyframes: 1, bytes: 21}, encoder: %{running: true}}} =
               Session.snapshot(session)

      Session.set_camera(session, false)
      assert %{camera: false} = Session.snapshot(session)
      assert FakeCamera.state() == nil
      assert {:media, false, false} = List.last(sent_on_channel(session))

      # A frame already on its way when the camera stopped isn't sent.
      send(session, {:camera, :video_frame, %{bytes: frame, keyframe: true, timestamp_ms: 1_040}})
      assert MobWebrtc.get_stats(peer(session)).rtp_sent[track] == length(packets)
    end

    test "the camera waits for its permission and an active call" do
      {session, _signal} = connected_host()
      Session.set_camera_access(session, :granted)
      Session.set_camera(session, true)
      assert %{camera: false} = Session.snapshot(session)
      assert FakeCamera.state() == nil

      {session, _signal, _video} = active_call(false)
      Session.set_camera_access(session, :denied)
      Session.set_camera(session, true)
      assert %{camera: false, camera_access: :denied} = Session.snapshot(session)
      assert FakeCamera.state() == nil
    end

    test "a keyframe request from the other phone asks the encoder for one" do
      {session, _signal, _video} = active_call()
      %{local_video_track: video_track, local_track: audio_track} = :sys.get_state(session)
      Fake.emit(peer(session), {:keyframe_request, audio_track})
      Fake.emit(peer(session), {:keyframe_request, video_track})
      # The peer forwards the events, then the session handles them.
      :sys.get_state(peer(session))
      :sys.get_state(session)
      assert %{keyframe_requests: 1} = FakeCamera.state()
    end

    test "flip switches the running stream's camera, or the next one's" do
      {session, _signal, _video} = active_call()
      Session.flip_camera(session)
      assert %{facing: :back} = Session.snapshot(session)
      assert %{facing: :back} = FakeCamera.state()

      Session.set_camera(session, false)
      Session.flip_camera(session)
      Session.set_camera(session, true)
      assert %{facing: :front} = Session.snapshot(session)
      assert %{opts: [facing: :front] ++ _} = FakeCamera.state()
    end

    test "a camera error turns the camera off and tells the other phone" do
      {session, _signal, _video} = active_call()
      send(session, {:camera, :video_error, :permission_denied})

      assert %{camera: false, camera_access: :denied} =
               await(session, &(&1.camera_access == :denied))

      assert FakeCamera.state() == nil
      assert {:media, false, false} = List.last(sent_on_channel(session))
    end

    test "a camera still stopping (Android, over 5 s) counts as off" do
      {session, _signal, _video} = active_call()
      FakeCamera.stop_with({:error, :stopping})
      Session.set_camera(session, false)
      assert %{camera: false, call: :active} = Session.snapshot(session)
      assert {:media, false, false} = List.last(sent_on_channel(session))

      Session.set_camera(session, true)
      assert %{camera: true} = Session.snapshot(session)
      FakeCamera.stop_with({:error, :stopping})
      from_peer(session, {:call, :end})
      assert %{call: :idle, camera: false} = await(session, &(&1.call == :idle))
      assert FakeCamera.state() == nil
    end

    test "what a stopped stream sent never goes out with the next one" do
      {session, _signal, _video} = active_call()
      track = :sys.get_state(session).local_video_track

      # Off, flip and on queued; behind them, a frame and an error the old
      # stream sent before its stop.
      :sys.suspend(session)
      Session.set_camera(session, false)
      Session.flip_camera(session)
      Session.set_camera(session, true)
      FakeCamera.frame(<<0, 0, 0, 1, 0x65, 1, 2>>, true, 1_000)
      send(session, {:camera, :video_error, {:encoder, :old_stream}})
      :sys.resume(session)

      assert %{camera: true, facing: :back, error: nil} = Session.snapshot(session)
      assert %{facing: :back} = FakeCamera.state()
      assert MobWebrtc.get_stats(peer(session)).rtp_sent[track] == nil
    end

    test "their media message shows their camera, only during a call" do
      {session, _signal} = connected_host()
      from_peer(session, {:media, false, true})
      Process.sleep(20)
      assert %{remote_camera: false} = Session.snapshot(session)

      {session, _signal, _video} = active_call(false)
      from_peer(session, {:media, false, true})
      assert %{remote_camera: true} = await(session, & &1.remote_camera)

      from_peer(session, {:call, :end})
      assert %{call: :idle, remote_camera: false} = await(session, &(&1.call == :idle))
    end

    test "their video is decoded while a call is active" do
      {session, _signal} = connected_host()
      Fake.emit(peer(session), {:track, %{id: "remote-video", kind: :video}})
      Session.snapshot(session)
      assert :sys.get_state(session).video == nil

      Session.set_mic(session, :granted)
      Session.start_call(session)
      from_peer(session, {:call, :accept})
      await(session, &(&1.call == :active))
      video = :sys.get_state(session).video
      assert %{track: "remote-video", view_id: "remote_video"} = :sys.get_state(video)
      assert Session.remote_view() == :remote_video

      Session.end_call(session)
      Session.snapshot(session)
      refute Process.alive?(video)
    end
  end

  # An active call with both phones' video tracks known and, unless
  # `camera` is false, this phone's camera on; its MobWebrtc.Video.
  defp active_call(camera \\ true) do
    {session, signal} = connected_host()
    Fake.emit(peer(session), {:track, %{id: "remote-audio", kind: :audio}})
    Fake.emit(peer(session), {:track, %{id: "remote-video", kind: :video}})
    Session.set_mic(session, :granted)
    Session.set_camera_access(session, :granted)
    Session.start_call(session)
    from_peer(session, {:call, :accept})
    await(session, &(&1.call == :active))
    assert FakeAudio.state()
    video = :sys.get_state(session).video
    assert is_pid(video)

    if camera do
      Session.set_camera(session, true)
      assert %{camera: true} = Session.snapshot(session)
      assert FakeCamera.state()
    end

    {session, signal, video}
  end

  defp assert_media_stopped(video) do
    assert FakeAudio.state() == nil
    assert FakeCamera.state() == nil
    refute Process.alive?(video)
  end

  describe "setup" do
    test "a welcome that arrives before the connect task reports is kept" do
      {session, _signal, _code} =
        start(:host, signal_url: FakeSignal.url(self(), greet: {:welcome, :host, false, @stun}))

      assert %{status: :waiting, role: :host} = await(session, &(&1.status == :waiting))
    end

    test "a message right behind the connect result waits for the buffered ones" do
      url = FakeSignal.url(self(), greet: {:welcome, :host, false, @stun}, hold: true)
      {session, signal, _code} = start(:host, signal_url: url)
      assert_receive {:fake_signal, ^signal, {:held, connecting}}

      # Mailbox order: the welcome (buffered), the connect result, then
      # peer_joined. A peer_joined handled before the welcome finds no role.
      :sys.suspend(session)
      ref = Process.monitor(connecting)
      send(connecting, :release)
      assert_receive {:DOWN, ^ref, :process, ^connecting, :normal}
      FakeSignal.push(signal, :peer_joined)
      :sys.resume(session)

      assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}
      assert %{status: :negotiating, role: :host} = Session.snapshot(session)
    end

    test "a slow network doesn't block subscribers" do
      {:ok, session} =
        Session.start(
          role: :host,
          signal: FakeSignal,
          signal_url: FakeSignal.url(self(), delay: 400),
          name_as: nil,
          device: nil
        )

      {micros, {:ok, snapshot}} = :timer.tc(fn -> Session.subscribe(session) end)
      assert snapshot.status == :creating
      assert micros < 100_000
      assert_receive {:fake_signal, _signal, {:connected, "K7Q2MX"}}, 2_000

      assert %{status: :connecting, code: "K7Q2MX", signaling: :connected} =
               await(session, &(&1.signaling == :connected))

      Session.leave(session)
    end

    test "leave says bye on the channel and to the server, then stops" do
      {session, signal} = connected_host()
      peer = peer(session)
      ref = Process.monitor(session)
      peer_ref = Process.monitor(peer)

      assert :ok = Session.leave(session)
      assert_receive {:fake_signal, ^signal, {:sent, :bye}}
      assert_receive {:fake_signal, ^signal, :closed}
      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
      assert_receive {:DOWN, ^peer_ref, :process, ^peer, _}
      assert_receive {:teleport_session, ^session, %{status: :ended}}
    end

    test "losing signaling after connecting keeps the call" do
      {session, signal} = connected_host()
      Process.exit(signal, :kill)

      assert %{status: :connected, signaling: :closed} =
               await(session, &(&1.signaling == :closed))
    end

    test "losing signaling while waiting fails the invite" do
      {session, signal, _} = start(:host)
      FakeSignal.push(signal, {:welcome, :host, false, @stun})
      FakeSignal.push(signal, {:closed, :econnreset})

      assert %{status: :failed, error: "Lost the connection to Teleport" <> _} =
               Session.snapshot(session)
    end
  end
end
