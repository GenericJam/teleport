defmodule Teleport.ScreensTest do
  # async: false: the session is registered under one name, and Mob.State
  # (recent peers) is shared.
  use Mob.ScreenCase, async: false

  import Teleport.TestSession

  alias Teleport.{
    ChatScreen,
    FakeCamera,
    HomeScreen,
    InviteScreen,
    JoinScreen,
    Session,
    Settings,
    SettingsScreen,
    Style,
    UI,
    VerifyScreen,
    VideoScreen,
    VoiceScreen
  }

  setup do
    Settings.clear_recent_peers()
    :ok
  end

  defp registered_session(opts \\ []) do
    {session, signal} = connected_host([name_as: Teleport.Session] ++ opts)
    assert Session.whereis() == session
    {session, signal}
  end

  defp assert_scrolls(view, body, footer) do
    assert_renderable(view)
    scroll = find(view, :scroll)
    assert scroll, "#{inspect(view.module)} doesn't scroll"
    assert text(scroll) =~ body
    refute text(scroll) =~ footer
    assert text(view) =~ footer
  end

  # A body taller than the screen (an iPhone SE's 667 points) scrolls under
  # the status bar; the footer stays below it, outside the scroll.
  describe "Pages" do
    test "the body scrolls, the footer after push_down stays out of it" do
      page = UI.page([UI.title_text("Body", 20), UI.push_down(), UI.body("Footer")])
      assert %{type: :column, children: [scroll, footer]} = page
      assert %{type: :scroll, props: %{weight: 1}} = scroll
      assert text(scroll) =~ "Body"
      refute text(scroll) =~ "Footer"
      assert text(footer) == "Footer"
      assert stray_children(page) == []

      # The top padding is outside the Scroll (a ScrollView that meets the
      # status bar draws under it), and a margin parts its edge from the footer.
      assert %{props: %{padding_top: 16}} = page
      assert %{children: [content]} = scroll
      refute Map.has_key?(content.props, :padding_top)
      assert %{props: %{padding_top: 12}} = footer
    end

    test "without a footer everything scrolls; inside a Scroll nothing more does" do
      assert %{children: [%{type: :scroll} = scroll]} = UI.page([UI.body("Only")])
      assert text(scroll) == "Only"

      flat = UI.page([UI.body("Body"), UI.push_down(), UI.body("Footer")], fill_height: false)
      refute find(flat, :scroll)
      assert text(flat) == "Body Footer"
      assert stray_children(flat) == []
    end

    test "every page scrolls its body, the footer below it" do
      Settings.remember_peer("Sam")
      assert_scrolls(mount_screen(HomeScreen), "Create invite", "No account")
      assert_scrolls(mount_screen(JoinScreen), "Paste from clipboard", "Join")

      session = active_call()
      assert_scrolls(mount_screen(VerifyScreen), "DTLS-SRTP", "The words match")
      assert_scrolls(mount_screen(VoiceScreen), "Maya R.", "Speaker")

      view = mount_screen(VideoScreen) |> render_info({:permission, :camera, :denied})
      assert_scrolls(view, "Camera access is off", "Open Settings")
      Session.end_call(session)
    end
  end

  describe "Home" do
    test "renders the design's actions and navigates" do
      view = mount_screen(HomeScreen)
      assert_renderable(view)
      assert text(view) =~ "Create invite"
      assert text(view) =~ "Join with a code"
      assert text(view) =~ "No account. End-to-end encrypted."
      refute text(view) =~ "RECENT PEERS"

      assert navigated_to(render_info(view, {:tap, :create})) == InviteScreen
      assert navigated_to(render_info(view, {:tap, :join})) == JoinScreen
      assert navigated_to(render_info(view, {:tap, :settings})) == SettingsScreen
    end

    test "lists recent peers with Re-pair" do
      Settings.remember_peer("Maya R.")
      view = mount_screen(HomeScreen)
      assert_renderable(view)
      assert text(view) =~ "RECENT PEERS"
      assert text(view) =~ "Maya R."
      assert text(view) =~ "Last session just now"
      assert navigated_to(render_info(view, {:tap, {:repair, "Maya R."}})) == InviteScreen
    end

    test "a join link opens Enter code with the code" do
      view =
        render_info(
          mount_screen(HomeScreen),
          {:link, %{url: "teleport://join/k7q2mx", source: :running}}
        )

      assert navigated_to(view) == JoinScreen
      assert {:push, JoinScreen, %{"code" => "K7Q2MX"}} = view.socket.__mob__.nav_action
    end

    test "another link shows a note instead" do
      view =
        render_info(
          mount_screen(HomeScreen),
          {:link, %{url: "teleport://nope", source: :running}}
        )

      assert assigns(view).note =~ "isn't a Teleport invite"
    end
  end

  describe "Enter code" do
    test "validates as you type" do
      view = mount_screen(JoinScreen)
      assert_renderable(view)
      refute text(view) =~ "Valid"

      view = render_info(view, {:change, :input, "k7q2mx"})
      assert text(view) =~ "Valid Teleport code: K7Q2MX"

      view = render_info(view, {:change, :input, "K7Q2M0"})
      assert text(view) =~ "That isn't a Teleport code"

      view =
        render_info(
          view,
          {:change, :input, "https://teleport.teleport-signal.workers.dev/j/K7Q2MX"}
        )

      assert text(view) =~ "Valid Teleport code: K7Q2MX"
    end

    test "a second Join while joining doesn't restart the join" do
      view = mount_screen(JoinScreen) |> render_info({:change, :input, "K7Q2MX"})
      view = %{view | socket: Mob.Socket.assign(view.socket, joining: true, status: :connecting)}
      view = render_info(view, {:tap, :join})
      assert %{joining: true, status: :connecting, session: nil} = assigns(view)
      assert Session.whereis() == nil
    end

    test "Join with a bad code does nothing" do
      view =
        mount_screen(JoinScreen)
        |> render_info({:change, :input, "nope"})
        |> render_info({:tap, :join})

      assert assigns(view).joining == false
      assert Session.whereis() == nil
    end
  end

  describe "Verify" do
    test "shows the four words, the route and the peer's name" do
      {session, _signal} = registered_session()
      %{safety_words: [w1, w2, w3, w4]} = Session.snapshot(session)

      view = mount_screen(VerifyScreen)
      assert_renderable(view)
      text = text(view)
      for word <- [w1, w2, w3, w4], do: assert(text =~ word)
      assert text =~ "Check that Maya R.'s screen shows the same four words."
      assert text =~ "DTLS-SRTP"

      assert %{
               status: :connected,
               role: :host,
               code: "K7Q2MX",
               peer_name: "Maya R.",
               safety_words: [_, _, _, _]
             } =
               assigns(view)
    end

    test "matching words confirm them, remember the peer and open Chat" do
      {session, _signal} = registered_session(verify: false)
      view = mount_screen(VerifyScreen)
      refute assigns(view).verified

      view = render_info(view, {:tap, match_tag(view)})
      assert navigated_to(view) == ChatScreen
      assert %{verified: true} = await(session, & &1.verified)
      assert [%{name: "Maya R."}] = Settings.recent_peers()
    end

    test "a tap on words a replacement made stale confirms nothing" do
      {session, signal} = registered_session(verify: false)
      view = mount_screen(VerifyScreen)
      stale = match_tag(view)

      view = render_info(view, replace_peer(session, signal))
      assert match_tag(view) != stale

      render_info(view, {:tap, stale})
      assert %{verified: false, status: :connected} = Session.snapshot(session)
    end

    test "different words disconnect and go Home with a note" do
      {session, _signal} = registered_session()
      ref = Process.monitor(session)
      view = mount_screen(VerifyScreen) |> render_info({:tap, :mismatch})
      assert navigated_to(view) == HomeScreen

      assert {:reset, HomeScreen, %{"note" => "Disconnected: the safety words didn't match" <> _},
              _} = view.socket.__mob__.nav_action

      assert_receive {:DOWN, ^ref, :process, ^session, :normal}
    end
  end

  describe "Chat" do
    test "shows messages with Delivered and sends from the composer" do
      {session, _signal} = registered_session()
      view = mount_screen(ChatScreen)
      assert_renderable(view)
      assert text(view) =~ "Direct · encrypted"

      view = view |> render_info({:change, :draft, "hello"}) |> render_info({:tap, :send})
      assert assigns(view).draft == ""
      [%{id: id}] = await(session, &match?([_], &1.messages)).messages
      from_peer(session, {:ack, id})
      from_peer(session, {:msg, "m2", "hi Ana", System.os_time(:millisecond)})
      await(session, &match?([_, _], &1.messages))

      view = render_info(view, receive_snapshot(session, &match?([_, _], &1.messages)))

      assert [%{text: "hello", delivered: true, from: :me}, %{text: "hi Ana", from: :peer}] =
               assigns(view).messages

      assert text(view) =~ "Delivered"
      assert text(view) =~ "hi Ana"
    end

    test "an incoming call shows the Join / Decline sheet" do
      {session, _signal} = registered_session()
      view = mount_screen(ChatScreen)
      from_peer(session, {:call, :start_voice})
      view = render_info(view, receive_snapshot(session, &(&1.call == :incoming)))
      assert assigns(view).call == :incoming
      assert find(view, :sheet)
      assert text(view) =~ "Maya R. is calling"

      render_info(view, {:tap, :decline})
      assert %{call: :idle} = await(session, &(&1.call == :idle))
      assert {:call, :decline} = List.last(sent_on_channel(session))
    end

    test "the peer leaving shows the Re-pair banner" do
      {session, _signal} = registered_session()
      view = mount_screen(ChatScreen)
      from_peer(session, :bye)
      view = render_info(view, receive_snapshot(session, &(&1.status == :peer_left)))
      assert text(view) =~ "Maya R. left. Pair again to keep talking."
      assert navigated_to(render_info(view, {:tap, :repair})) == InviteScreen
    end

    test "a replaced peer sends Chat back to Verify and locks chat and calls" do
      {session, signal} = registered_session()
      view = mount_screen(ChatScreen)
      assert find(view, :canvas) && assigns(view).verified

      snapshot = replace_peer(session, signal)
      view = render_info(view, snapshot)
      assert assigns(view).verified == false
      assert navigated_to(view) == VerifyScreen
      refute find(view, :box, id: :call)
    end

    test "Chat mounted again in the same session shows each message once" do
      Settings.put_keep_history(true)
      on_exit(fn -> Settings.put_keep_history(false) end)
      {session, _signal} = registered_session()
      view = mount_screen(ChatScreen)
      Session.send_chat(session, "hello")
      render_info(view, receive_snapshot(session, &match?([_], &1.messages)))
      assert [%{text: "hello"}] = Settings.history("Maya R.")

      # As after a reverification: the session keeps its messages.
      view = mount_screen(ChatScreen)
      assert [%{text: "hello"}] = assigns(view).previous ++ assigns(view).messages

      [%{id: id}] = Session.snapshot(session).messages
      from_peer(session, {:ack, id})
      render_info(view, receive_snapshot(session, &match?([%{delivered: true}], &1.messages)))
      assert [%{text: "hello", delivered: true}] = Settings.history("Maya R.")
    end

    test "a replaced peer during a call ends on Verify, though Voice is on top" do
      {session, signal} = registered_session()
      Session.set_mic(session, :granted)
      {:ok, router} = Mob.Screen.start_link(ChatScreen, %{})
      chat = Mob.Screen.get_screen_pid(router)
      send(chat, {:tap, :call})
      await_screen(router, VoiceScreen)
      voice = Mob.Screen.get_screen_pid(router)

      # Voice is slow to leave: Chat sees the new connection while Voice is
      # still the active screen, so the router drops Chat's navigation.
      :sys.suspend(voice)
      Teleport.FakeSignal.push(signal, {:peer_left, :bye})
      Teleport.FakeSignal.push(signal, :peer_joined)
      assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}

      Teleport.FakeSignal.push(
        signal,
        {:signal, %{"kind" => "answer", "description" => answer()}}
      )

      await(session, &(&1.status == :connected and &1.safety_words != nil))
      :sys.get_state(chat)
      :sys.get_state(router)
      assert Mob.Screen.get_current_module(router) == VoiceScreen
      :sys.resume(voice)

      await_screen(router, VerifyScreen)
      GenServer.stop(router)
    end

    test "a call the session refused leaves Voice, and reverification follows" do
      {session, signal} = registered_session()
      Session.set_mic(session, :granted)
      {:ok, router} = Mob.Screen.start_link(ChatScreen, %{})
      chat = Mob.Screen.get_screen_pid(router)

      # Chat taps Call on a snapshot the replacement already outdated: the
      # session refuses the call, and Chat pushes Voice all the same.
      :sys.suspend(chat)
      send(chat, {:tap, :call})
      replace_peer(session, signal)
      :sys.resume(chat)

      await_screen(router, VerifyScreen)
      assert %{call: :idle, verified: false} = Session.snapshot(session)
      GenServer.stop(router)
    end
  end

  describe "Voice call" do
    test "shows the ringing state, then the timer, and returns when it ends" do
      {session, _signal} = registered_session()
      Session.set_mic(session, :granted)
      Session.start_call(session)
      view = mount_screen(VoiceScreen)
      assert_renderable(view)
      assert text(view) =~ "Ringing…"
      assert text(view) =~ "Maya R."
      refute video_button(view).props.on_tap

      from_peer(session, {:call, :accept})
      view = render_info(view, receive_snapshot(session, &(&1.call == :active)))
      assert text(view) =~ ~r/\d\d:\d\d/
      assert video_button(view).props.on_tap

      from_peer(session, {:call, :end})
      view = render_info(view, receive_snapshot(session, &(&1.call == :idle)))
      assert view.socket.__mob__.nav_action == {:pop}
    end

    test "Video opens the video screen, which turns the camera on" do
      session = active_call()
      view = mount_screen(VoiceScreen) |> render_info({:tap, :video})
      assert {:push, VideoScreen, %{"camera" => "on"}} = view.socket.__mob__.nav_action

      view = mount_screen(VideoScreen, %{"camera" => "on"})
      assert_received :camera_on
      render_info(view, :camera_on)
      assert %{camera: true} = await(session, & &1.camera)
      assert FakeCamera.state()
    end

    test "their camera coming on opens the video screen" do
      session = active_call()
      view = mount_screen(VoiceScreen)
      from_peer(session, {:media, false, true})
      view = render_info(view, receive_snapshot(session, & &1.remote_camera))
      assert navigated_to(view) == VideoScreen
    end
  end

  describe "Video call" do
    test "their video fills the screen under the bars, with my self-view" do
      session = active_call(camera: true)
      from_peer(session, {:media, false, true})
      await(session, & &1.remote_camera)
      view = mount_screen(VideoScreen)
      assert_renderable(view)

      # The 390 × 844 screen the host stands in for, covered by the video.
      assert %{props: %{id: :remote_video, width: 390, height: 844, fit: :cover}} =
               find(view, :native_view, module: MobWebrtc.VideoView)

      assert %{props: %{id: :self_view, width: 104, height: 152}} =
               find(view, :native_view, module: MobCamera.PreviewView)

      text = text(view)
      assert text =~ "Maya R."
      assert text =~ ~r/\d\d:\d\d/
      assert text =~ "Direct · encrypted"
      refute text =~ "Camera off"

      for label <- ["Mute microphone", "Turn camera off", "Flip camera", "Open chat", "End call"],
          do: assert(find(view, :box, accessibility_label: label), "no #{label} button")

      # Nothing toggled off: no button on the light background.
      refute find(view, :box, background: Style.text())
    end

    test "cameras off: their avatar and name, Camera off, and the toggles invert" do
      session = active_call()
      Session.set_muted(session, true)
      await(session, & &1.muted)
      view = mount_screen(VideoScreen)
      assert_renderable(view)

      refute find(view, :native_view)
      assert find(view, :text, text: "MR")
      assert [_, _] = find_all(view, :text, text: "Camera off")

      assert %{props: %{background: light}} =
               find(view, :box, accessibility_label: "Turn camera on")

      assert %{props: %{background: ^light}} =
               find(view, :box, accessibility_label: "Unmute microphone")

      assert light == Style.text()
    end

    test "the bar drives the call: camera, flip, chat, end" do
      session = active_call(camera: true)
      view = mount_screen(VideoScreen)

      render_info(view, {:tap, :flip})
      assert %{facing: :back} = await(session, &(&1.facing == :back))

      render_info(view, {:tap, :camera})
      assert %{camera: false} = await(session, &(not &1.camera))
      assert FakeCamera.state() == nil

      assert {:pop_to, ChatScreen} = render_info(view, {:tap, :chat}).socket.__mob__.nav_action
      assert %{call: :active} = Session.snapshot(session)

      assert {:pop_to, ChatScreen} = render_info(view, {:tap, :end}).socket.__mob__.nav_action
      assert %{call: :idle} = await(session, &(&1.call == :idle))
    end

    test "the call ending elsewhere returns to Chat" do
      session = active_call(camera: true)
      view = mount_screen(VideoScreen)
      from_peer(session, {:call, :end})
      # Earlier snapshots in the mailbox are idle too (before the call).
      view = render_info(view, {:teleport_session, session, await(session, &(&1.call == :idle))})
      assert {:pop_to, ChatScreen} = view.socket.__mob__.nav_action
      assert FakeCamera.state() == nil
    end

    test "a refused camera shows Camera access is off, and the call carries on" do
      session = active_call()
      view = mount_screen(VideoScreen) |> render_info({:permission, :camera, :denied})
      assert_renderable(view)
      assert text(view) =~ "Camera access is off"
      assert find(view, :box, accessibility_label: "Open Settings")
      # Only nodes: a stray UI.push_down/0 marker blanks the page on a device.
      assert stray_children(tree(view)) == []

      assert %{camera_access: :denied, camera: false, call: :active} =
               await(session, &(&1.camera_access == :denied))

      view = render_info(view, {:tap, :dismiss_camera_prompt})
      refute text(view) =~ "Camera access is off"
      assert find(view, :box, accessibility_label: "Turn camera on")

      render_info(view, {:permission, :camera, :granted})
      assert %{camera: true, camera_access: :granted} = await(session, & &1.camera)
    end
  end

  describe "Return to call" do
    test "Chat in a call leads back to Voice, or to Video with a camera on" do
      session = active_call()
      view = mount_screen(ChatScreen)
      assert find(view, :box, id: :return_to_call)
      assert navigated_to(render_info(view, {:tap, :return_to_call})) == VoiceScreen

      from_peer(session, {:media, false, true})
      view = render_info(view, receive_snapshot(session, & &1.remote_camera))
      assert navigated_to(render_info(view, {:tap, :return_to_call})) == VideoScreen

      Session.end_call(session)
      view = render_info(view, {:teleport_session, session, await(session, &(&1.call == :idle))})
      refute find(view, :box, id: :return_to_call)
    end
  end

  # An active call on the registered session, with the camera permission
  # granted and, with `camera: true`, this phone's camera on.
  defp active_call(opts \\ []) do
    {session, _signal} = registered_session()
    Session.set_mic(session, :granted)
    Session.set_camera_access(session, :granted)
    Session.start_call(session)
    from_peer(session, {:call, :accept})
    await(session, &(&1.call == :active))

    if opts[:camera] do
      Session.set_camera(session, true)
      await(session, & &1.camera)
    end

    session
  end

  defp video_button(view), do: find(view, :box, accessibility_label: "Switch to video")

  defp stray_children(%{children: children}),
    do: Enum.flat_map(List.wrap(children), &if(is_map(&1), do: stray_children(&1), else: [&1]))

  defp stray_children(_node), do: []

  describe "Settings" do
    test "renders and keeps the name" do
      view = mount_screen(SettingsScreen, %{"parent" => self()})
      assert_renderable(view)
      assert text(view) =~ "Keep chat history"
      assert text(view) =~ "TURN"

      render_info(view, {:change, :name, "Ana  "})
      assert Settings.name() == "Ana"
      Settings.put_name("")
    end

    test "clearing recent peers tells Home" do
      Settings.remember_peer("Maya R.")
      view = mount_screen(SettingsScreen, %{"parent" => self()})
      render_info(view, {:alert, :clear})
      assert_received :recent_peers_changed
      assert Settings.recent_peers() == []
    end
  end

  # The other slot changes hands; the new connection's first snapshot with
  # its safety words, as a screen would get it.
  defp replace_peer(session, signal) do
    %{connection: old} = Session.snapshot(session)
    Teleport.FakeSignal.push(signal, {:peer_left, :bye})
    Teleport.FakeSignal.push(signal, :peer_joined)
    assert_receive {:fake_signal, ^signal, {:sent, {:signal, %{"kind" => "offer"}}}}
    Teleport.FakeSignal.push(signal, {:signal, %{"kind" => "answer", "description" => answer()}})

    receive_snapshot(
      session,
      &(&1.connection > old and &1.status == :connected and &1.safety_words != nil)
    )
  end

  # The tag the rendered "The words match" button sends.
  defp match_tag(view) do
    %{props: %{on_tap: {_screen, tag}}} =
      find(view, :box, accessibility_label: "The words match")

    tag
  end

  # The session's next snapshot matching `check`, as the screen would get it.
  defp receive_snapshot(session, check) do
    receive do
      {:teleport_session, ^session, snapshot} = message ->
        if check.(snapshot), do: message, else: receive_snapshot(session, check)
    after
      1_000 -> flunk("no matching snapshot")
    end
  end

  # Polls a real router until `module` is the active screen (2 s at most).
  defp await_screen(router, module, tries \\ 200) do
    cond do
      Mob.Screen.get_current_module(router) == module ->
        :ok

      tries == 0 ->
        flunk("never reached #{inspect(module)}")

      true ->
        Process.sleep(10)
        await_screen(router, module, tries - 1)
    end
  end
end
