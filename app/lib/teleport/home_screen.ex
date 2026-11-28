defmodule Teleport.HomeScreen do
  @moduledoc """
  Home (the handoff's `Main.dc.html`): the wordmark and settings, the
  headline, Create invite / Join with a code, and the recent peers kept on
  this phone. A `teleport://join/CODE` link (tapped in WhatsApp, say) opens
  Enter code with the code filled in, which joins at once.

  Params: `%{"note" => text}` shows a one-off note (why the last session
  ended).
  """
  use Mob.Screen

  import Mob.Sigil

  alias Mob.Socket

  alias Teleport.{
    Code,
    Format,
    Icons,
    InviteScreen,
    JoinScreen,
    Settings,
    SettingsScreen,
    Style,
    UI
  }

  def mount(params, _session, socket) do
    {:ok,
     Socket.assign(socket,
       recent_peers: Settings.recent_peers(),
       note: params["note"]
     )}
  end

  def render(assigns) do
    settings = {self(), :settings}

    UI.page(
      [
        ~MOB"""
        <Row fill_width={true} align={:center}>
          <Row fill_width={false} gap={10} align={:center}>
            {Icons.canvas(:logo, 28, Style.accent())}
            <Text
              text="Teleport"
              font={:display_bold}
              text_size={22}
              letter_spacing={-0.4}
              text_color={Style.text()}
              fill_width={false}
            />
          </Row>
          <Spacer />
          {UI.icon_button(:settings, settings, "Settings")}
        </Row>
        """,
        UI.stack(
          [
            ~MOB|<Text
  text={"Straight to them.\nNothing in between."}
  font={:display}
  text_size={40}
  line_height={1.05}
  letter_spacing={-1.2}
  text_color={Style.text()}
  fill_width={true}
/>|,
            UI.body(
              "Voice and messages go straight between two phones, end-to-end encrypted. Pair with a short code.",
              size: 16
            )
          ],
          12
        ),
        UI.stack(
          [
            action_card(:create, :user_plus, "Create invite", "Send them a code or a link", true),
            action_card(
              :join,
              :log_in,
              "Join with a code",
              "Paste or type the code they sent",
              false
            )
          ],
          12
        ),
        recent_peers(assigns.recent_peers),
        UI.push_down(),
        if(assigns.note, do: UI.notice(assigns.note, :info)),
        ~MOB"""
        <Row fill_width={true} gap={8} align={:center}>
          {Icons.canvas(:lock, 16, Style.muted())}
          <Text text="No account. End-to-end encrypted." text_size={13} text_color={Style.muted()} />
        </Row>
        """
      ],
      gap: 28,
      top: 12
    )
  end

  defp action_card(tag, icon, title, subtitle, primary) do
    {bg, fg, sub, border} =
      if primary,
        do: {Style.accent(), Style.on_accent(), Style.on_accent(), nil},
        else: {Style.surface(), Style.text(), Style.muted(), Style.control()}

    tap = {self(), tag}

    ~MOB"""
    <Box
      id={tag}
      fill_width={true}
      background={bg}
      corner_radius={20}
      border_color={border}
      border_width={if(border, do: 1)}
      padding_left={20}
      padding_right={20}
      padding_top={18}
      padding_bottom={18}
      on_tap={tap}
      on_press_out={UI.held()}
      accessibility_label={title}
      accessibility_role="button"
    >
      <Row fill_width={true} gap={14} align={:center}>
        {Icons.canvas(icon, 24, fg)}
        <Column weight={1} gap={2}>
          <Text text={title} font={:semibold} text_size={17} text_color={fg} />
          <Text text={subtitle} text_size={13} text_color={sub} />
        </Column>
        {Icons.canvas(:chevron_right, 20, fg)}
      </Row>
    </Box>
    """
  end

  defp recent_peers([]), do: nil

  defp recent_peers(peers) do
    rows =
      peers
      |> Enum.with_index()
      |> Enum.map(fn {peer, i} -> peer_row(peer, i == length(peers) - 1) end)

    UI.stack(
      [
        ~MOB"""
        <Row fill_width={true} align={:center}>
          {UI.overline("Recent peers")}
          <Spacer />
          <Text
            text="Stored on this phone only"
            text_size={12}
            text_color={Style.muted()}
            fill_width={false}
          />
        </Row>
        """,
        UI.card(rows, radius: 18)
      ],
      10
    )
  end

  defp peer_row(peer, last) do
    repair = {self(), {:repair, peer.name}}

    row = ~MOB"""
    <Row
      fill_width={true}
      gap={12}
      padding_left={16}
      padding_right={16}
      padding_top={14}
      padding_bottom={14}
      align={:center}
    >
      {UI.avatar(peer.name)}
      <Column weight={1} gap={2}>
        <Text text={peer.name} font={:medium} text_size={15} text_color={Style.text()} />
        <Text
          text={"Last session " <> Format.ago(peer.last_session)}
          text_size={13}
          text_color={Style.muted()}
        />
      </Column>
      <Box
        fill_width={false}
        height={44}
        corner_radius={12}
        border_color={Style.control()}
        border_width={1}
        padding_left={14}
        padding_right={14}
        align="center"
        on_tap={repair}
        on_press_out={UI.held()}
        accessibility_label={"Re-pair with " <> peer.name}
        accessibility_role="button"
      >
        <Text
          text="Re-pair"
          font={:medium}
          text_size={14}
          text_color={Style.accent()}
          fill_width={false}
        />
      </Box>
    </Row>
    """

    if last, do: row, else: [row, UI.divider()]
  end

  def handle_info({:tap, :create}, socket),
    do: {:noreply, Socket.push_screen(socket, InviteScreen)}

  def handle_info({:tap, {:repair, _name}}, socket),
    do: {:noreply, Socket.push_screen(socket, InviteScreen)}

  def handle_info({:tap, :join}, socket), do: {:noreply, Socket.push_screen(socket, JoinScreen)}

  def handle_info({:tap, :settings}, socket),
    do: {:noreply, Socket.push_screen(socket, SettingsScreen, %{"parent" => self()})}

  def handle_info({:link, %{url: url}}, socket) do
    case Code.from_link(url) do
      {:ok, code} -> {:noreply, Socket.push_screen(socket, JoinScreen, %{"code" => code})}
      :error -> {:noreply, Socket.assign(socket, :note, "That link isn't a Teleport invite.")}
    end
  end

  # Settings cleared the list; this screen stayed alive under it.
  def handle_info(:recent_peers_changed, socket),
    do: {:noreply, Socket.assign(socket, :recent_peers, Settings.recent_peers())}

  def handle_info(_message, socket), do: {:noreply, socket}
end
