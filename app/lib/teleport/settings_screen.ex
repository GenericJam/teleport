defmodule Teleport.SettingsScreen do
  @moduledoc """
  Settings (not mocked in the handoff; built from the same pieces): the
  display name the other phone sees, keep chat history (off by default,
  this phone only), clear recent peers, and an honest note on what goes
  where.

  Params: `%{"parent" => pid}`, the Home screen underneath, told when the
  recent peers change.
  """
  use Mob.Screen

  import Mob.Sigil

  alias Mob.Socket
  alias Teleport.{Settings, Style, UI}

  @version Mix.Project.config()[:version]

  @privacy """
  Teleport has no accounts. To pair, both phones talk briefly to a small Teleport server that passes along how to reach each other; it never sees your messages or hears your calls. Calls and messages then go between the phones, end-to-end encrypted (DTLS-SRTP).

  To get through home routers, phones ask a STUN server for their public address. When no direct path can be found, an encrypted relay (TURN, run by Cloudflare) forwards the traffic: it can't read or hear it, and Teleport shows "Relayed" whenever one is in use.
  """

  def mount(params, _session, socket) do
    {:ok,
     Socket.assign(socket,
       parent: params["parent"],
       name: Settings.name(),
       keep_history: Settings.keep_history?(),
       recent_count: length(Settings.recent_peers())
     )}
  end

  def render(assigns) do
    back = {self(), :back}
    name = {self(), :name}
    history = {self(), :history}
    clear = {self(), :clear}

    page =
      UI.page(
        [
          UI.header(back, "Back", nil, "Settings"),
          UI.stack(
            [
              UI.overline("Your name"),
              ~MOB"""
              <TextField
                id={:name}
                value={@name}
                placeholder="Shown to the person you pair with"
                on_change={name}
                on_blur={name}
                background={Style.surface()}
                border_color={Style.control()}
                border_width={1}
                corner_radius={14}
                padding={14}
                text_size={16}
                text_color={Style.text()}
                placeholder_color={Style.muted()}
                max_length={40}
              />
              """,
              UI.body("Sent only to the phone you pair with.", size: 13)
            ],
            8
          ),
          UI.card([
            ~MOB"""
            <Row fill_width={true} gap={12} padding={16} align={:center}>
              <Column weight={1} gap={2}>
                <Text text="Keep chat history" font={:medium} text_size={15} text_color={Style.text()} />
                <Text
                  text="Off by default. Kept only on this phone."
                  text_size={13}
                  text_color={Style.muted()}
                />
              </Column>
              <Toggle id={:history} value={@keep_history} on_change={history} color={Style.accent()} />
            </Row>
            """
          ]),
          UI.button(clear_label(assigns.recent_count), clear, :danger,
            id: :clear,
            disabled: assigns.recent_count == 0
          ),
          UI.stack(
            [
              UI.overline("About"),
              UI.body(String.trim(@privacy), size: 14),
              UI.body("Teleport #{@version}", size: 13)
            ],
            10
          )
        ],
        gap: 24,
        top: 8,
        bottom: 32,
        fill_height: false
      )

    ~MOB"""
    <Scroll background={Style.bg()}>
      {page}
    </Scroll>
    """
  end

  defp clear_label(0), do: "No recent peers"
  defp clear_label(1), do: "Clear 1 recent peer"
  defp clear_label(n), do: "Clear #{n} recent peers"

  def handle_info({:change, :name, value}, socket) do
    Settings.put_name(value)
    {:noreply, Socket.assign(socket, :name, value)}
  end

  def handle_info({:blur, :name}, socket),
    do: {:noreply, Socket.assign(socket, :name, Settings.name())}

  def handle_info({:change, :history, value}, socket) do
    Settings.put_keep_history(value)
    {:noreply, Socket.assign(socket, :keep_history, value)}
  end

  def handle_info({:tap, :clear}, socket) do
    {:noreply,
     Mob.Alert.alert(socket,
       title: "Clear recent peers?",
       message: "Their names and any kept chat history are deleted from this phone.",
       buttons: [
         [label: "Clear", style: :destructive, action: :clear],
         [label: "Cancel", style: :cancel]
       ]
     )}
  end

  def handle_info({:alert, :clear}, socket) do
    Settings.clear_recent_peers()
    if is_pid(socket.assigns.parent), do: send(socket.assigns.parent, :recent_peers_changed)
    {:noreply, Socket.assign(socket, :recent_count, 0)}
  end

  def handle_info({:tap, :back}, socket), do: {:noreply, Socket.pop_screen(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}
end
