defmodule Teleport.JoinScreen do
  @moduledoc """
  Enter code (the handoff's `Join.dc.html`, paste mode only: no scanner):
  a code field, Paste from clipboard, inline validation of a code or an
  invite link, and Join. It starts a guest session and moves on to Verify
  once the phones are connected.

  Params: `%{"code" => code}` (from a `teleport://join/CODE` link) fills the
  field and joins at once.
  """
  use Mob.Screen

  import Mob.Sigil

  require Logger

  alias Mob.Socket
  alias Teleport.{Code, Session, SessionView, Settings, Style, UI, VerifyScreen}

  def mount(params, _session, socket) do
    socket =
      socket
      |> SessionView.blank()
      |> Socket.assign(input: params["code"] || "", joining: false, verified_pushed: false)

    if params["code"], do: {:ok, join(socket)}, else: {:ok, socket}
  end

  def render(assigns) do
    back = {self(), :back}
    paste = {self(), :paste}
    join = {self(), :join}
    change = {self(), :input}
    parsed = Code.parse(assigns.input)
    busy = assigns.joining and assigns.status not in [:failed, :peer_left, :ended]

    UI.page(
      [
        UI.header(back, "Back", nil, "Enter their code"),
        UI.stack(
          [
            ~MOB|<Text text="Their code or invite link" font={:medium} text_size={13} text_color={Style.muted()} />|,
            ~MOB"""
            <TextField
              id={:code}
              value={@input}
              placeholder="K7Q2MX"
              on_change={change}
              on_submit={join}
              font={:mono}
              text_size={20}
              letter_spacing={2}
              background={Style.surface()}
              border_color={Style.control()}
              border_width={1}
              corner_radius={16}
              padding={14}
              text_color={Style.text()}
              placeholder_color={Style.muted()}
              disabled={busy}
            />
            """,
            UI.button("Paste from clipboard", paste, :secondary,
              icon: :clipboard,
              disabled: busy
            ),
            validation(assigns.input, parsed),
            session_line(assigns)
          ],
          14
        ),
        UI.push_down(),
        UI.button(if(busy, do: "Connecting…", else: "Join"), join, :primary,
          id: :join,
          disabled: busy or parsed == :error
        )
      ],
      gap: 20,
      top: 8,
      bottom: 28
    )
  end

  defp validation("", _parsed), do: nil
  defp validation(_input, {:ok, code}), do: UI.notice("Valid Teleport code: #{code}", :ok)

  defp validation(_input, :error),
    do: UI.notice("That isn't a Teleport code. Codes are 6 letters and digits.", :error)

  defp session_line(%{joining: false}), do: nil

  defp session_line(%{status: :failed, error: error}),
    do: UI.notice(error || "Couldn't join", :error)

  defp session_line(%{status: :peer_left}), do: UI.notice("They closed the invite", :error)

  defp session_line(%{status: :negotiating}),
    do: UI.notice("Found them. Connecting securely…", :info)

  defp session_line(_assigns), do: UI.notice("Connecting…", :info)

  def handle_info({:change, :input, value}, socket),
    do: {:noreply, Socket.assign(socket, :input, value)}

  def handle_info({:tap, :paste}, socket) do
    case Mob.Clipboard.get(socket) do
      {:clipboard, :ok, text} -> {:noreply, Socket.assign(socket, :input, String.trim(text))}
      {:clipboard, :empty} -> {:noreply, Mob.Alert.toast(socket, "The clipboard is empty")}
    end
  end

  # A second tap or return queued behind the first must not restart the
  # join (Session.start ends the running one); only a failed join retries.
  def handle_info({tag, :join}, %{assigns: %{joining: true, status: status}} = socket)
      when tag in [:tap, :submit] and status not in [:failed, :peer_left, :ended],
      do: {:noreply, socket}

  def handle_info({tag, :join}, socket) when tag in [:tap, :submit], do: {:noreply, join(socket)}

  def handle_info({:tap, :back}, socket) do
    if socket.assigns.joining, do: Session.leave()
    {:noreply, Socket.pop_screen(socket)}
  end

  def handle_info({:teleport_session, pid, snapshot}, %{assigns: %{session: pid}} = socket) do
    socket = SessionView.assign_snapshot(socket, snapshot)
    {:noreply, maybe_verify(socket)}
  end

  # A link that arrives while this screen shows replaces what was typed.
  def handle_info({:link, %{url: url}}, socket) do
    case Code.from_link(url) do
      {:ok, code} -> {:noreply, socket |> Socket.assign(:input, code) |> join()}
      :error -> {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  def terminate(_reason, %{assigns: %{joining: true, verified_pushed: false}}),
    do: Session.leave()

  def terminate(_reason, _socket), do: :ok

  defp join(socket) do
    with {:ok, code} <- Code.parse(socket.assigns.input),
         {:ok, pid} <- Session.start(role: :guest, code: code, name: Settings.name()) do
      socket
      |> SessionView.follow(pid)
      |> Socket.assign(input: code, joining: true)
    else
      :error ->
        socket

      {:error, reason} ->
        Logger.warning("[teleport] join session didn't start: #{inspect(reason)}")
        Socket.assign(socket, joining: true, status: :failed, error: "Couldn't start joining")
    end
  end

  defp maybe_verify(%{assigns: %{status: :connected, verified_pushed: false}} = socket) do
    socket
    |> Socket.assign(:verified_pushed, true)
    |> Socket.reset_to(VerifyScreen, %{}, transition: :push)
  end

  defp maybe_verify(socket), do: socket
end
