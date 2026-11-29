defmodule Teleport.VideoScreen do
  @moduledoc """
  Video call (the handoff's `Video.dc.html`): the other phone's video fills
  the screen (`MobWebrtc.VideoView`, aspect-fill), under a top bar with their
  name, the mono call timer and the route pill. The self-view sits top
  right, 108 × 156 (`MobCamera.PreviewView`, "Camera off" without it). The
  bottom bar: mic, camera, flip, chat (back to Chat, where a "Return to
  call" bar leads here again) and end. A toggled-off mic or camera inverts
  to the light background. With their camera off, their avatar and name
  show instead of black.

  Voice's Video button opens this screen with `"camera" => "on"`, which turns
  this phone's camera on, asking for the permission first when the session
  doesn't have it. A refusal shows "Camera access is off" (SCREENS.md's
  failure state: icon, title, one sentence, one primary button): Open
  Settings, or carry on without the camera. The call stays a call either
  way; the screen leaves for Chat when it ends.
  """
  use Mob.Screen

  import Mob.Sigil

  alias Mob.Socket
  alias Teleport.{Camera, ChatScreen, Format, Icons, Session, SessionView, Style, UI}

  def mount(params, _session, socket) do
    socket =
      socket
      |> SessionView.subscribe()
      |> Socket.assign(now: now(), popped: false, camera_prompt: false, screen: screen_size())

    Process.send_after(self(), :tick, 1_000)
    send(self(), :leave_if_idle)
    if params["camera"] == "on", do: send(self(), :camera_on)
    {:ok, socket}
  end

  def render(%{camera_prompt: true}), do: camera_off_page()

  def render(assigns) do
    ~MOB"""
    <Box fill_width={true} fill_height={true} background={Style.video_bg()} align="center">
      {remote(assigns)}
      <Column fill_width={true} fill_height={true}>
        {top_bar(assigns)}
        {UI.trailing(self_view(assigns))}
        <Column fill_width={true} weight={1} />
        {bottom_bar(assigns)}
      </Column>
    </Box>
    """
  end

  # The page sits between the safe area's top and bottom insets; the video
  # covers it, the overflow cropped.
  defp remote(%{remote_camera: true, screen: {width, height}} = assigns) do
    %{top: top, bottom: bottom} = assigns[:safe_area] || %{top: 0, bottom: 0}
    {page_w, page_h} = {round(width), round(height - top - bottom)}

    ~MOB"""
    <Box width={page_w} height={page_h} align="center">
      {MobWebrtc.video_view(id: Session.remote_view(), width: page_w, height: page_h, fit: :cover)}
    </Box>
    """
  end

  defp remote(assigns) do
    name = Format.peer_name(assigns.peer_name)

    UI.stack(
      [
        UI.avatar(assigns.peer_name, 120),
        UI.title_text(name, 22, align: "center"),
        UI.body("Camera off", size: 13, color: soft_text(), align: "center")
      ],
      10,
      align: :center
    )
  end

  defp top_bar(assigns) do
    name = Format.peer_name(assigns.peer_name)
    timer = SessionView.timer_line(assigns)

    ~MOB"""
    <Row
      fill_width={true}
      align={:center}
      background={0xB80B0F14}
      padding_left={20}
      padding_right={20}
      padding_top={12}
      padding_bottom={16}
    >
      <Column weight={1} gap={2}>
        <Text text={name} font={:semibold} text_size={17} text_color={Style.text()} max_lines={1} />
        <Text text={timer} font={:mono} text_size={13} text_color={soft_text()} />
      </Column>
      {UI.pill(SessionView.pill_text(assigns), icon: :lock)}
    </Row>
    """
  end

  defp self_view(assigns) do
    soft = soft_text()

    inner =
      if assigns.camera,
        do: Camera.preview_view(id: :self_view, width: 104, height: 152),
        else: ~MOB(<Text text="Camera off" text_size={12} text_color={soft} fill_width={false} />)

    ~MOB"""
    <Box padding_top={16} padding_right={16} fill_width={false}>
      <Box
        id={:self_view_frame}
        width={108}
        height={156}
        corner_radius={16}
        background={0xFF2A3442}
        border_color={Style.bg()}
        border_width={2}
        align="center"
      >
        {inner}
      </Box>
    </Box>
    """
  end

  defp bottom_bar(assigns) do
    bottom = (assigns[:safe_area] && assigns.safe_area.bottom) || 0
    mic_on = assigns.mic == :granted
    active = assigns.call == :active

    ~MOB"""
    <Row
      fill_width={true}
      align={:center}
      background={0xD90B0F14}
      padding_left={20}
      padding_right={20}
      padding_top={20}
      padding_bottom={20 + bottom}
    >
      {control(:mute, if(assigns.muted, do: :mic_off, else: :mic), if(assigns.muted, do: "Unmute microphone", else: "Mute microphone"), assigns.muted, mic_on)}
      <Spacer />
      {control(:camera, :video, if(assigns.camera, do: "Turn camera off", else: "Turn camera on"), not assigns.camera, active)}
      <Spacer />
      {control(:flip, :flip_camera, "Flip camera", false, active)}
      <Spacer />
      {control(:chat, :chat, "Open chat", false, true)}
      <Spacer />
      {UI.icon_button(:phone_end, {self(), :end}, "End call", id: :end, size: 56, icon_size: 24, background: Style.danger(), color: Style.white(), border: nil)}
    </Row>
    """
  end

  # The mockup's secondary text on video (#C3CDD8).
  defp soft_text, do: 0xFFC3CDD8

  # `off` inverts to the light background (a muted mic, a camera turned off).
  defp control(id, icon, label, off, enabled) do
    {bg, fg} =
      cond do
        not enabled -> {Style.surface(), Style.muted()}
        off -> {Style.text(), Style.bg()}
        true -> {Style.control(), Style.text()}
      end

    UI.icon_button(icon, if(enabled, do: {self(), id}), label,
      id: id,
      size: 56,
      icon_size: 22,
      background: bg,
      color: fg,
      border: nil
    )
  end

  defp camera_off_page do
    settings = {self(), :open_settings}
    dismiss = {self(), :dismiss_camera_prompt}
    accent = Style.accent()

    UI.page(
      [
        UI.stack(
          [
            ~MOB"""
            <Box width={72} height={72} corner_radius={36} background={Style.accent_soft()} align="center">
              {Icons.canvas(:video, 30, accent)}
            </Box>
            """,
            UI.title_text("Camera access is off", 26, align: "center"),
            UI.body(
              "Allow Teleport to use the camera in Settings to send video. The call carries on meanwhile.",
              align: "center"
            )
          ],
          16,
          align: :center
        ),
        UI.push_down(),
        UI.stack(
          [
            UI.button("Open Settings", settings, :primary, id: :open_settings),
            UI.button("Continue without camera", dismiss, :secondary, id: :dismiss_camera_prompt)
          ],
          10
        )
      ],
      top: 120,
      bottom: 28
    )
  end

  def handle_info({:teleport_session, pid, snapshot}, %{assigns: %{session: pid}} = socket) do
    # The camera stopped for want of the permission (revoked mid-call).
    denied_now = snapshot.camera_access == :denied and socket.assigns.camera_access != :denied

    socket =
      socket
      |> SessionView.assign_snapshot(snapshot)
      |> Socket.assign(:camera_prompt, socket.assigns.camera_prompt or denied_now)

    {:noreply, maybe_leave(socket)}
  end

  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, 1_000)
    {:noreply, Socket.assign(socket, :now, now())}
  end

  def handle_info(:camera_on, socket), do: {:noreply, camera_on(socket)}

  def handle_info({:tap, :mute}, socket) do
    Session.set_muted(not socket.assigns.muted)
    {:noreply, socket}
  end

  def handle_info({:tap, :camera}, %{assigns: %{camera: true}} = socket) do
    Session.set_camera(false)
    {:noreply, socket}
  end

  def handle_info({:tap, :camera}, socket), do: {:noreply, camera_on(socket)}

  def handle_info({:tap, :flip}, socket) do
    Session.flip_camera()
    {:noreply, socket}
  end

  def handle_info({:tap, :chat}, socket), do: {:noreply, Socket.pop_to(socket, ChatScreen)}

  def handle_info({:tap, :end}, socket) do
    Session.end_call()
    {:noreply, leave(socket)}
  end

  def handle_info({:permission, :camera, :granted}, socket) do
    Session.set_camera_access(:granted)
    Session.set_camera(true)
    {:noreply, socket}
  end

  def handle_info({:permission, :camera, :denied}, socket) do
    Session.set_camera_access(:denied)
    {:noreply, Socket.assign(socket, :camera_prompt, true)}
  end

  def handle_info({:tap, :open_settings}, socket) do
    Mob.Device.open_settings(:app)
    {:noreply, Socket.assign(socket, :camera_prompt, false)}
  end

  def handle_info({:tap, :dismiss_camera_prompt}, socket),
    do: {:noreply, Socket.assign(socket, :camera_prompt, false)}

  def handle_info(:leave_if_idle, socket), do: {:noreply, maybe_leave(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  # Asked each time the camera goes on while the session lacks it: a
  # permission turned on in Settings since is picked up then.
  defp camera_on(%{assigns: %{camera_access: :granted}} = socket) do
    Session.set_camera(true)
    socket
  end

  defp camera_on(socket), do: Mob.Permissions.request(socket, :camera)

  defp maybe_leave(%{assigns: %{call: :idle, popped: false}} = socket), do: leave(socket)
  defp maybe_leave(socket), do: socket

  defp leave(socket), do: socket |> Socket.assign(:popped, true) |> Socket.pop_to(ChatScreen)

  # Points (iOS) or dp (Android), from mob's screen geometry NIF; the
  # mockup's 390 × 844 where there is none (the host, a window not up yet).
  # Read once, at mount: the app is locked to portrait phone screens
  # (mob.exs ios_target_devices / ios_orientations, the Android activity's
  # screenOrientation), so the screen doesn't change under a call.
  defp screen_size do
    case Code.ensure_loaded?(:mob_nif) && :mob_nif.screen_info() do
      %{width: width, height: height} when width > 0 and height > 0 -> {width, height}
      _none -> {390, 844}
    end
  end

  defp now, do: System.os_time(:millisecond)
end
