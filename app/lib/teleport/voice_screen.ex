defmodule Teleport.VoiceScreen do
  @moduledoc """
  Voice call (the handoff's `Voice.dc.html`): the route pill, the peer's
  avatar in two rings, the name, a mono call timer, Mute, Speaker, Video and
  End.

  The screen follows the session's `call` state: ringing (`:outgoing`),
  `:active` (timer running), and back to Chat when the call goes `:idle`
  (ended or declined by either side). Speaker is shown but not adjustable:
  `MobWebrtc.Audio` has no output-route control yet (the voice stream uses
  each platform's default route for voice chat). Video, once the call is
  active, opens `Teleport.VideoScreen` with this phone's camera on; their
  camera coming on opens it too, so their video is seen.
  """
  use Mob.Screen

  import Mob.Sigil

  alias Mob.Socket
  alias Teleport.{Format, Session, SessionView, Style, UI, VideoScreen}

  def mount(_params, _session, socket) do
    socket = socket |> SessionView.subscribe() |> Socket.assign(now: now(), popped: false)
    Process.send_after(self(), :tick, 1_000)
    # Chat pushes this screen right after asking for the call; a call the
    # session refused (its connection was replaced meanwhile) is :idle from
    # the start, and no later snapshot need come to say so.
    send(self(), :leave_if_idle)
    {:ok, socket}
  end

  def render(assigns) do
    mute = {self(), :mute}
    end_call = {self(), :end}
    name = Format.peer_name(assigns.peer_name)

    UI.page(
      [
        UI.pill(SessionView.pill_text(assigns), icon: :lock),
        ~MOB"""
        <Box width={220} height={220} align="center">
          <Canvas width={220} height={220} draw={rings()} />
          {UI.avatar(assigns.peer_name, 140)}
        </Box>
        """,
        UI.stack(
          [
            UI.title_text(name, 30, align: "center"),
            ~MOB|<Text
  text={SessionView.timer_line(assigns)}
  font={:mono}
  text_size={16}
  text_color={Style.muted()}
  text_align="center"
  fill_width={false}
/>|,
            notes(assigns)
          ],
          6,
          align: :center
        ),
        UI.push_down(),
        ~MOB"""
        <Row fill_width={true} gap={12} align={:start}>
          {control(:mute, if(assigns.muted, do: :mic_off, else: :mic), if(assigns.muted, do: "Unmute", else: "Mute"), mute, assigns.muted, assigns.mic == :granted)}
          {control(:speaker, :speaker, "Speaker", nil, true, false)}
          {control(:video, :video, "Video", {self(), :video}, false, assigns.call == :active, "Switch to video")}
        </Row>
        """,
        ~MOB"""
        <Column width={88} gap={8}>
          {UI.centered(UI.icon_button(:phone_end, end_call, "End call", id: :end, size: 72, icon_size: 26, background: Style.danger(), color: Style.white(), border: nil))}
          <Text text="End" text_size={13} text_color={Style.muted()} text_align="center" />
        </Column>
        """
      ],
      gap: 20,
      top: 24,
      bottom: 32,
      align: :center
    )
  end

  defp rings do
    [
      Mob.Canvas.circle(110, 110, 109, color: 0x405EEAD4, width: 2),
      Mob.Canvas.circle(110, 110, 89, color: 0x805EEAD4, width: 2)
    ]
  end

  defp control(id, icon, label, tap, on, enabled, a11y \\ nil) do
    {bg, fg} = if on, do: {Style.text(), Style.bg()}, else: {Style.control(), Style.text()}
    {bg, fg} = if enabled, do: {bg, fg}, else: {Style.surface(), Style.muted()}

    ~MOB"""
    <Column weight={1} gap={8}>
      {UI.centered(UI.icon_button(icon, if(enabled, do: tap), a11y || label, id: id, size: 64, icon_size: 24, background: bg, color: fg, border: nil))}
      <Text text={label} text_size={13} text_color={Style.muted()} text_align="center" />
    </Column>
    """
  end

  defp notes(assigns) do
    UI.clean([
      if(assigns.mic == :denied,
        do:
          UI.body("Microphone access is off, so they can't hear you. Allow it in Settings.",
            size: 13,
            color: Style.danger_text(),
            align: "center"
          )
      ),
      if(assigns.peer_muted,
        do: UI.body("#{Format.peer_name(assigns.peer_name)} is muted", size: 13, align: "center")
      )
    ])
  end

  def handle_info({:teleport_session, pid, snapshot}, %{assigns: %{session: pid}} = socket) do
    camera_came_on = snapshot.remote_camera and not socket.assigns.remote_camera
    socket = socket |> SessionView.assign_snapshot(snapshot) |> maybe_leave()

    if camera_came_on and snapshot.call == :active and not socket.assigns.popped,
      do: {:noreply, Socket.push_screen(socket, VideoScreen)},
      else: {:noreply, socket}
  end

  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, 1_000)
    {:noreply, Socket.assign(socket, :now, now())}
  end

  def handle_info({:tap, :mute}, socket) do
    Session.set_muted(not socket.assigns.muted)
    {:noreply, socket}
  end

  def handle_info({:tap, :video}, socket),
    do: {:noreply, Socket.push_screen(socket, VideoScreen, %{"camera" => "on"})}

  def handle_info({:tap, :end}, socket) do
    Session.end_call()
    {:noreply, socket |> Socket.assign(:popped, true) |> Socket.pop_screen()}
  end

  def handle_info(:leave_if_idle, socket), do: {:noreply, maybe_leave(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp maybe_leave(%{assigns: %{call: :idle, popped: false}} = socket),
    do: socket |> Socket.assign(:popped, true) |> Socket.pop_screen()

  defp maybe_leave(socket), do: socket

  defp now, do: System.os_time(:millisecond)
end
