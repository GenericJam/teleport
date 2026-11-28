defmodule Teleport.ScreensTest do
  # async: false: the session is registered under one name, and Mob.State
  # (recent peers) is shared.
  use Mob.ScreenCase, async: false

  import Teleport.TestSession

  alias Teleport.{
    ChatScreen,
    HomeScreen,
    InviteScreen,
    JoinScreen,
    Session,
    Settings,
    SettingsScreen,
    VerifyScreen,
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

      from_peer(session, {:call, :accept})
      view = render_info(view, receive_snapshot(session, &(&1.call == :active)))
      assert text(view) =~ ~r/\d\d:\d\d/

      from_peer(session, {:call, :end})
      view = render_info(view, receive_snapshot(session, &(&1.call == :idle)))
      assert view.socket.__mob__.nav_action == {:pop}
    end
  end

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
