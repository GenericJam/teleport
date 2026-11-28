defmodule Teleport.VerifyScreen do
  @moduledoc """
  Verify (the handoff's `Verify.dc.html`): the phones are connected; both
  show four safety words derived from the two DTLS fingerprints
  (`Teleport.SafetyWords`) and the route the packets take. Matching words
  go on to Chat (and the peer joins Recent peers); different words end the
  session and go Home with a note: someone may have swapped the invite.
  """
  use Mob.Screen

  import Mob.Sigil

  alias Mob.Socket
  alias Teleport.{ChatScreen, Format, HomeScreen, Session, SessionView, Settings, Style, UI}

  @mismatch "Disconnected: the safety words didn't match, so someone may have intercepted the invite. Make a new one and send it another way."

  def mount(_params, _session, socket), do: {:ok, SessionView.subscribe(socket)}

  def render(assigns) do
    # The connection these words belong to rides on the tap: a replacement
    # can land between this render and the tap.
    match = {self(), {:match, assigns.connection}}
    mismatch = {self(), :mismatch}
    home = {self(), :home}
    live = assigns.status in [:connected, :reconnecting]

    UI.page(
      [
        UI.stack(
          [
            ~MOB"""
            <Row fill_width={false} gap={10} align={:center}>
              {UI.avatar("You", 52, initials: "You", background: 0xFF24324A, text_size: 15)}
              <Canvas width={64} height={12} draw={dashes()} />
              {UI.avatar(assigns.peer_name, 52, background: 0xFF3A2A1E)}
            </Row>
            """,
            UI.title_text(headline(assigns), 28, align: "center"),
            UI.body(
              "Check that #{Format.possessive(assigns.peer_name)} screen shows the same four words. If they match, no one is listening in.",
              align: "center"
            )
          ],
          16,
          align: :center
        ),
        words(assigns.safety_words),
        UI.card([
          UI.detail_row("Route", route_label(assigns.route)),
          UI.detail_row("Encryption", "DTLS-SRTP"),
          UI.detail_row("Relay server", relay_label(assigns.route),
            color: if(assigns.route == :relayed, do: Style.text(), else: Style.accent()),
            last: true
          )
        ]),
        UI.push_down(),
        if(live,
          do:
            UI.stack(
              [
                UI.button("The words match", match, :primary,
                  icon: :check,
                  disabled: assigns.safety_words == nil
                ),
                UI.button("They don't match — disconnect", mismatch, :danger)
              ],
              10
            ),
          else:
            UI.stack(
              [
                UI.notice(gone_line(assigns), :error),
                UI.button("Back to Home", home, :secondary)
              ],
              10
            )
        )
      ],
      gap: 24,
      top: 32,
      bottom: 28
    )
  end

  defp dashes do
    [Mob.Canvas.line(2, 6, 62, 6, color: Style.accent(), width: 2, cap: :round, dash: [4, 5])]
  end

  defp headline(%{route: :relayed}), do: "Connected through a relay"
  defp headline(%{route: route}) when route in [:direct, :local], do: "Connected directly"
  defp headline(_assigns), do: "Connected"

  defp words(nil) do
    UI.notice(
      "Safety words aren't available for this connection. Don't trust it with anything private.",
      :error
    )
  end

  defp words([a, b, c, d]) do
    ~MOB"""
    <Column fill_width={true} gap={10}>
      <Row fill_width={true} gap={10}>
        {word(a)}
        {word(b)}
      </Row>
      <Row fill_width={true} gap={10}>
        {word(c)}
        {word(d)}
      </Row>
    </Column>
    """
  end

  defp word(text) do
    ~MOB"""
    <Box
      weight={1}
      background={Style.surface()}
      corner_radius={16}
      border_color={Style.control()}
      border_width={1}
      padding_top={18}
      padding_bottom={18}
      padding_left={12}
      padding_right={12}
      align="center"
    >
      <Text
        text={text}
        font={:display}
        text_size={20}
        text_color={Style.text()}
        text_align="center"
        fill_width={false}
      />
    </Box>
    """
  end

  @doc false
  def route_label(:direct), do: "Direct peer-to-peer"
  def route_label(:local), do: "Local network"
  def route_label(:relayed), do: "Relayed (TURN) · still encrypted"
  def route_label(_route), do: "Checking…"

  defp relay_label(:relayed), do: "TURN (can't read it)"
  defp relay_label(nil), do: "—"
  defp relay_label(_route), do: "None"

  defp gone_line(%{status: :peer_left} = assigns),
    do: "#{Format.peer_name(assigns.peer_name)} left."

  defp gone_line(%{error: error}) when is_binary(error), do: error
  defp gone_line(_assigns), do: "The connection ended."

  def handle_info({:teleport_session, pid, snapshot}, %{assigns: %{session: pid}} = socket),
    do: {:noreply, SessionView.assign_snapshot(socket, snapshot)}

  def handle_info({:tap, {:match, connection}}, socket) do
    if socket.assigns.peer_name not in [nil, ""],
      do: Settings.remember_peer(socket.assigns.peer_name)

    Session.verify(connection)
    {:noreply, Socket.reset_to(socket, ChatScreen, %{}, transition: :push)}
  end

  def handle_info({:tap, :mismatch}, socket) do
    Session.leave()
    {:noreply, Socket.reset_to(socket, HomeScreen, %{"note" => @mismatch}, transition: :pop)}
  end

  def handle_info({:tap, :home}, socket) do
    Session.leave()
    {:noreply, Socket.reset_to(socket, HomeScreen, %{}, transition: :pop)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}
end
