defmodule Teleport.InviteScreen do
  @moduledoc """
  Share invite (the handoff's `Invite.dc.html`, without the QR code and the
  second step): starts a host session, shows the room's code large in mono,
  copies the join link or hands it to another app, and waits. When the other
  phone has connected it moves on to Verify by itself: the server carries
  their reply, so there is nothing to scan back.
  """
  use Mob.Screen

  import Mob.Sigil

  require Logger

  alias Mob.Socket
  alias Teleport.{Icons, Session, SessionView, Settings, Style, UI, VerifyScreen}

  def mount(_params, _session, socket) do
    socket = Socket.assign(socket, verified_pushed: false)
    {:ok, start_session(socket)}
  end

  defp start_session(socket) do
    case Session.start(role: :host, name: Settings.name()) do
      {:ok, pid} ->
        SessionView.follow(socket, pid)

      {:error, reason} ->
        Logger.warning("[teleport] invite session didn't start: #{inspect(reason)}")

        socket
        |> SessionView.blank()
        |> Socket.assign(status: :failed, error: "Couldn't start an invite")
    end
  end

  def render(assigns) do
    back = {self(), :back}
    copy = {self(), :copy}
    share = {self(), :share}
    retry = {self(), :retry}
    ready = is_binary(assigns.join_url)

    UI.page(
      [
        UI.header(back, "Back", nil, "Share your invite"),
        code_card(assigns),
        if(ready,
          do:
            UI.stack(
              [
                ~MOB|<Text text="Or send this link" font={:medium} text_size={13} text_color={Style.muted()} />|,
                link_row(assigns.join_url, copy),
                UI.button("Share via another app", share, :secondary, icon: :share)
              ],
              8
            )
        ),
        UI.push_down(),
        if(assigns.status == :failed,
          do: UI.button("Make a new invite", retry, :primary),
          else:
            UI.body(
              "When they open the link or enter the code, both phones show four safety words to compare.",
              size: 14
            )
        )
      ],
      gap: 20,
      top: 8,
      bottom: 28
    )
  end

  defp code_card(assigns) do
    code = assigns.code || "······"

    UI.card(
      [
        UI.overline("Invite code"),
        ~MOB"""
        <Text
          text={spaced(code)}
          font={:mono}
          text_size={34}
          letter_spacing={2}
          text_color={Style.text()}
          fill_width={false}
        />
        """,
        status_line(assigns)
      ],
      radius: 24,
      padding: 22,
      gap: 14,
      align: :center
    )
  end

  defp spaced(code), do: code |> String.graphemes() |> Enum.join(" ")

  defp status_line(%{status: :failed, error: error}),
    do: UI.notice(error || "Something went wrong", :error)

  defp status_line(%{status: status}) do
    {text, color} =
      case status do
        :creating -> {"Preparing a secure invite…", Style.muted()}
        :connecting -> {"Preparing a secure invite…", Style.muted()}
        :waiting -> {"Waiting for them to join…", Style.muted()}
        :negotiating -> {"They're here. Connecting…", Style.accent()}
        :connected -> {"Connected", Style.accent()}
        :peer_left -> {"They left before connecting", Style.danger_text()}
        _ -> {"", Style.muted()}
      end

    ~MOB"""
    <Row fill_width={false} gap={8} align={:center}>
      {Icons.canvas(:clock, 14, color)}
      <Text text={text} text_size={13} text_color={color} fill_width={false} />
    </Row>
    """
  end

  defp link_row(url, copy) do
    # The decoration sits on a Box: an iOS row draws no corners or border.
    ~MOB"""
    <Box
      fill_width={true}
      background={Style.surface()}
      corner_radius={14}
      border_color={Style.control()}
      border_width={1}
      padding_left={14}
      padding_right={6}
      padding_top={6}
      padding_bottom={6}
    >
      <Row fill_width={true} gap={8} align={:center}>
        <Text
          text={url}
          font={:mono}
          text_size={13}
          text_color={Style.text()}
          max_lines={1}
          weight={1}
        />
        <Box
          id={:copy}
          fill_width={false}
          height={44}
          corner_radius={10}
          background={Style.accent()}
          padding_left={14}
          padding_right={14}
          align="center"
          on_tap={copy}
          on_press_out={UI.held()}
          accessibility_label="Copy invite link"
          accessibility_role="button"
        >
          <Row fill_width={false} gap={6} align={:center}>
            {Icons.canvas(:copy, 16, Style.on_accent())}
            <Text
              text="Copy"
              font={:semibold}
              text_size={14}
              text_color={Style.on_accent()}
              fill_width={false}
            />
          </Row>
        </Box>
      </Row>
    </Box>
    """
  end

  def handle_info({:teleport_session, pid, snapshot}, %{assigns: %{session: pid}} = socket) do
    socket = SessionView.assign_snapshot(socket, snapshot)
    {:noreply, maybe_verify(socket)}
  end

  def handle_info({:tap, :copy}, %{assigns: %{join_url: url}} = socket) when is_binary(url) do
    {:noreply, socket |> Mob.Clipboard.put(url) |> Mob.Alert.toast("Copied", duration: :short)}
  end

  def handle_info({:tap, :share}, %{assigns: %{join_url: url, code: code}} = socket)
      when is_binary(url),
      do: {:noreply, Mob.Share.text(socket, "Join me on Teleport: #{url} (code #{code})")}

  def handle_info({:tap, :retry}, socket), do: {:noreply, start_session(socket)}

  # Reset rather than pop: after Re-pair this screen is the stack's root.
  def handle_info({:tap, :back}, socket) do
    Session.leave()
    {:noreply, Socket.reset_to(socket, Teleport.HomeScreen, %{}, transition: :pop)}
  end

  def handle_info({:mob_share, :error, reason}, socket),
    do: {:noreply, Mob.Alert.toast(socket, "Couldn't open the share sheet (#{reason})")}

  def handle_info(_message, socket), do: {:noreply, socket}

  # A back gesture pops this screen without a tap: the unused invite goes too.
  def terminate(_reason, %{assigns: %{verified_pushed: false}}), do: Session.leave()
  def terminate(_reason, _socket), do: :ok

  # Once, when the phones are connected: Verify replaces the stack, so a back
  # gesture can't return to an invite that is already used.
  defp maybe_verify(%{assigns: %{status: :connected, verified_pushed: false}} = socket) do
    socket
    |> Socket.assign(:verified_pushed, true)
    |> Socket.reset_to(VerifyScreen, %{}, transition: :push)
  end

  defp maybe_verify(socket), do: socket
end
