defmodule Teleport.ChatScreen do
  @moduledoc """
  Chat (the handoff's `Chat.dc.html`): the peer's name and connection
  status, the voice call button, messages with "Delivered" once the other
  phone acked them, and the composer. During a call (left with Video's chat
  button, or Back), a "Return to call" bar leads back to Video when a camera
  is on, else to Voice.

  A call from the other side shows a "{name} is calling" sheet with Join /
  Decline. The microphone permission is asked at the first call (started or
  joined), not at pairing. When the peer leaves, a banner offers Re-pair.
  Leaving (the back button) asks first, then ends the session.

  With "Keep chat history" on, the messages are also kept on this phone
  (`Teleport.Settings`) and shown again next time with the same peer.
  """
  use Mob.Screen

  import Mob.Sigil

  alias Mob.Socket

  alias Teleport.{
    Format,
    HomeScreen,
    Icons,
    InviteScreen,
    Session,
    SessionView,
    Settings,
    Style,
    UI,
    VerifyScreen,
    VideoScreen,
    VoiceScreen
  }

  @reverify_retry_ms 250

  def mount(_params, _session, socket) do
    socket =
      socket
      |> SessionView.subscribe()
      |> Socket.assign(
        draft: "",
        pending_call: nil,
        previous: [],
        history_for: nil,
        reverify_retry: false
      )

    {:ok, load_history(socket)}
  end

  def render(assigns) do
    send_tap = {self(), :send}
    draft = {self(), :draft}
    bottom = (assigns[:safe_area] && assigns.safe_area.bottom) || 0
    open = assigns.channel == :open and assigns.verified

    ~MOB"""
    <Column background={Style.bg()} fill_width={true} fill_height={true}>
      {header(assigns)}
      <Divider color={Style.control()} />
      {return_bar(assigns)}
      <Scroll anchor="bottom" weight={1}>
        <Column fill_width={true} padding={16} gap={10}>
          <Box fill_width={true} align="center">
            <Box
              fill_width={false}
              background={Style.surface()}
              corner_radius={10}
              padding_left={12}
              padding_right={12}
              padding_top={6}
              padding_bottom={6}
            >
              <Text
                text="Safety words verified · messages aren't stored on any server"
                text_size={12}
                text_color={Style.muted()}
                text_align="center"
                fill_width={false}
              />
            </Box>
          </Box>
          {Enum.map(assigns.previous ++ assigns.messages, &bubble/1)}
        </Column>
      </Scroll>
      {banner(assigns)}
      <Divider color={Style.control()} />
      <Row
        fill_width={true}
        gap={8}
        align={:center}
        background={Style.bg_raised()}
        padding_left={12}
        padding_right={12}
        padding_top={12}
        padding_bottom={12 + bottom}
      >
        <Box weight={1} height={44}>
          <TextField
            id={:composer}
            value={@draft}
            placeholder="Message"
            on_change={draft}
            on_submit={send_tap}
            height={44}
            background={Style.surface()}
            border_color={Style.control()}
            border_width={1}
            corner_radius={22}
            padding={12}
            text_size={15}
            text_color={Style.text()}
            placeholder_color={Style.muted()}
            max_length={4000}
            disabled={not open}
          />
        </Box>
        {UI.icon_button(:send, send_tap, "Send", id: :send, background: Style.accent(), color: Style.on_accent(), border: nil, icon_size: 18)}
      </Row>
      {incoming_sheet(assigns)}
    </Column>
    """
  end

  defp header(assigns) do
    back = {self(), :leave}
    call = {self(), :call}
    {status, color} = status_line(assigns)
    name = Format.peer_name(assigns.peer_name)
    can_call = assigns.channel == :open and assigns.call == :idle and assigns.verified

    ~MOB"""
    <Row
      fill_width={true}
      gap={10}
      align={:center}
      background={Style.bg_raised()}
      padding_left={16}
      padding_right={16}
      padding_top={8}
      padding_bottom={14}
    >
      {UI.icon_button(:back, back, "Leave chat", background: Style.transparent(), border: nil)}
      {UI.avatar(assigns.peer_name)}
      <Column weight={1} gap={2}>
        <Text text={name} font={:semibold} text_size={16} text_color={Style.text()} max_lines={1} />
        <Row fill_width={false} gap={6} align={:center}>
          <Box width={7} height={7} corner_radius={4} background={color} />
          <Text text={status} text_size={12} text_color={color} fill_width={false} />
        </Row>
      </Column>
      {if can_call, do: UI.icon_button(:phone, call, "Start voice call", id: :call, icon_size: 19)}
    </Row>
    """
  end

  @doc false
  def status_line(%{status: :connected, route: :relayed}),
    do: {"Relayed · encrypted", Style.accent()}

  def status_line(%{status: :connected}), do: {"Direct · encrypted", Style.accent()}
  def status_line(%{status: :reconnecting}), do: {"Reconnecting…", Style.amber()}
  def status_line(_assigns), do: {"Disconnected", Style.danger_text()}

  defp bubble(%{from: from} = message) do
    mine = from == :me

    {bg, fg} =
      if mine, do: {Style.accent(), Style.on_accent()}, else: {Style.surface_2(), Style.text()}

    meta =
      Format.clock(message.ts) <> if(mine and message.delivered, do: " · Delivered", else: "")

    # Mine sit on the trailing edge: an iOS column ignores its own `align`,
    # so each line is placed by a full-width box instead.
    place = if mine, do: &UI.trailing/1, else: & &1

    bubble = ~MOB"""
    <Box
      fill_width={false}
      background={bg}
      corner_radius={18}
      padding_left={14}
      padding_right={14}
      padding_top={10}
      padding_bottom={10}
    >
      <Text text={message.text} text_size={15} line_height={1.4} text_color={fg} fill_width={false} />
    </Box>
    """

    meta_line = ~MOB"""
    <Text
      text={meta}
      text_size={11}
      text_color={Style.muted()}
      padding_left={6}
      padding_right={6}
      fill_width={false}
    />
    """

    ~MOB"""
    <Column id={message.id} fill_width={true} gap={3}>
      {place.(bubble)}
      {place.(meta_line)}
    </Column>
    """
  end

  defp banner(%{status: status} = assigns) when status in [:peer_left, :failed, :ended] do
    repair = {self(), :repair}
    text = "#{Format.peer_name(assigns.peer_name)} left. Pair again to keep talking."

    ~MOB"""
    <Column fill_width={true} background={Style.surface()} padding={16} gap={12}>
      <Text text={text} text_size={14} text_color={Style.text()} />
      {UI.button("Re-pair", repair, :primary, height: 48)}
    </Column>
    """
  end

  defp banner(_assigns), do: nil

  defp return_bar(%{call: call} = assigns) when call in [:outgoing, :active] do
    back = {self(), :return_to_call}
    accent = Style.accent()
    icon = if assigns.camera or assigns.remote_camera, do: :video, else: :phone

    ~MOB"""
    <Box
      id={:return_to_call}
      fill_width={true}
      background={Style.accent_soft()}
      padding_left={16}
      padding_right={16}
      padding_top={12}
      padding_bottom={12}
      on_tap={back}
      on_press_out={UI.held()}
      accessibility_label="Return to call"
      accessibility_role="button"
    >
      <Row fill_width={true} gap={10} align={:center}>
        {Icons.canvas(icon, 16, accent)}
        <Text
          text="Return to call"
          font={:semibold}
          text_size={14}
          text_color={accent}
          fill_width={false}
        />
      </Row>
    </Box>
    """
  end

  defp return_bar(_assigns), do: nil

  defp incoming_sheet(%{call: :incoming} = assigns) do
    accept = {self(), :accept}
    decline = {self(), :decline}
    name = Format.peer_name(assigns.peer_name)

    ~MOB"""
    <Sheet
      id="incoming_call"
      detents={[:content]}
      background={Style.bg_raised()}
      on_dismiss={decline}
    >
      <Column fill_width={true} padding={24} gap={16}>
        {UI.centered(UI.avatar(assigns.peer_name, 72, text_size: 26))}
        {UI.title_text("#{name} is calling", 22, align: "center")}
        <Text
          text="Voice call · end-to-end encrypted"
          text_size={14}
          text_color={Style.muted()}
          text_align="center"
        />
        <Row fill_width={true} gap={12}>
          <Box weight={1}>
            {UI.button("Decline", decline, :danger, id: :decline)}
          </Box>
          <Box weight={1}>
            {UI.button("Join", accept, :primary, id: :accept, icon: :phone, height: 52)}
          </Box>
        </Row>
      </Column>
    </Sheet>
    """
  end

  defp incoming_sheet(_assigns), do: nil

  def handle_info({:teleport_session, pid, snapshot}, %{assigns: %{session: pid}} = socket) do
    socket = socket |> SessionView.assign_snapshot(snapshot) |> load_history() |> save_history()
    {:noreply, socket |> show_notice() |> reverify()}
  end

  def handle_info(:reverify, socket),
    do: {:noreply, socket |> Socket.assign(:reverify_retry, false) |> reverify()}

  def handle_info({:change, :draft, value}, socket),
    do: {:noreply, Socket.assign(socket, :draft, value)}

  def handle_info({tag, :send}, socket) when tag in [:tap, :submit] do
    Session.send_chat(socket.assigns.draft)
    {:noreply, Socket.assign(socket, :draft, "")}
  end

  def handle_info({:tap, :call}, socket), do: {:noreply, with_mic(socket, :start)}
  def handle_info({:tap, :accept}, socket), do: {:noreply, with_mic(socket, :accept)}

  def handle_info({tag, :decline}, socket) when tag in [:tap, :dismiss] do
    if socket.assigns.call == :incoming, do: Session.decline_call()
    {:noreply, socket}
  end

  def handle_info({:permission, :microphone, result}, socket) do
    Session.set_mic(result)
    {:noreply, socket |> Socket.assign(:mic, result) |> run_call(socket.assigns.pending_call)}
  end

  def handle_info({:tap, :leave}, socket) do
    if socket.assigns.status in [:connected, :reconnecting] do
      {:noreply,
       Mob.Alert.alert(socket,
         title: "End session?",
         message: "You'll need a new invite to talk again.",
         buttons: [
           [label: "End session", style: :destructive, action: :end_session],
           [label: "Cancel", style: :cancel]
         ]
       )}
    else
      handle_info({:alert, :end_session}, socket)
    end
  end

  def handle_info({:alert, :end_session}, socket) do
    Session.leave()
    {:noreply, Socket.reset_to(socket, HomeScreen, %{}, transition: :pop)}
  end

  def handle_info({:tap, :repair}, socket) do
    Session.leave()
    {:noreply, Socket.reset_to(socket, InviteScreen, %{}, transition: :push)}
  end

  def handle_info({:tap, :return_to_call}, %{assigns: assigns} = socket) do
    screen = if assigns.camera or assigns.remote_camera, do: VideoScreen, else: VoiceScreen
    {:noreply, Socket.push_screen(socket, screen)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # The permission is asked once, at the first call; a denial still joins
  # the call to listen.
  defp with_mic(%{assigns: %{mic: :unknown}} = socket, action) do
    socket
    |> Socket.assign(:pending_call, action)
    |> Mob.Permissions.request(:microphone)
  end

  defp with_mic(socket, action), do: run_call(socket, action)

  defp run_call(socket, nil), do: socket

  defp run_call(socket, :start) do
    Session.start_call()
    socket |> Socket.assign(:pending_call, nil) |> Socket.push_screen(VoiceScreen)
  end

  defp run_call(socket, :accept) do
    Session.accept_call()
    socket |> Socket.assign(:pending_call, nil) |> Socket.push_screen(VoiceScreen)
  end

  defp show_notice(%{assigns: %{notice: notice}} = socket) when is_binary(notice) do
    Session.clear_notice()
    Mob.Alert.toast(socket, notice)
  end

  defp show_notice(socket), do: socket

  # A new connection replaced the verified one (someone else took the other
  # slot, or the other phone came back): its words must be compared again.
  # Only the screen on top may navigate, and Voice can still be above Chat
  # (its pop not applied yet), where the request is dropped: it is made
  # again until it lands, which ends this screen and its retries.
  defp reverify(
         %{
           assigns: %{
             status: :connected,
             verified: false,
             safety_words: [_ | _],
             reverify_retry: false
           }
         } = socket
       ) do
    Process.send_after(self(), :reverify, @reverify_retry_ms)

    socket
    |> Socket.assign(:reverify_retry, true)
    |> Socket.reset_to(VerifyScreen, %{}, transition: :push)
  end

  defp reverify(socket), do: socket

  # Earlier messages with this peer, once its name is known. Those still in
  # the session come from the session: an earlier Chat of this session (one
  # before a reverification) saved them too.
  defp load_history(%{assigns: %{peer_name: name, history_for: nil} = assigns} = socket)
       when name not in [nil, ""] do
    current = MapSet.new(assigns.messages, & &1.id)
    previous = Enum.reject(Settings.history(name), &MapSet.member?(current, &1.id))
    Socket.assign(socket, previous: previous, history_for: name)
  end

  defp load_history(socket), do: socket

  defp save_history(%{assigns: %{history_for: name, messages: [_ | _]}} = socket)
       when is_binary(name) do
    Settings.put_history(name, socket.assigns.previous ++ socket.assigns.messages)
    socket
  end

  defp save_history(socket), do: socket
end
