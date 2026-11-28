defmodule Teleport.Signal.Message do
  @moduledoc """
  The signaling protocol's JSON text frames (docs/contracts.md §1) as Elixir
  terms.

  From the server (`decode/1`):

    * `{:welcome, :host | :guest, peer_present, ice_servers}`: `peer_present`
      says the other peer is already connected (this side reconnected);
      `ice_servers` are in the shape `MobWebrtc.start_peer/1` takes (atom keys).
    * `:peer_joined`, `:pong`.
    * `{:peer_left, :bye | :disconnected}`: the other peer said bye, or only
      its signaling socket went away (its call may still be up). A Worker
      that sends no reason is read as `:disconnected`: a real departure also
      says `bye` on the phones' own channel.
    * `{:signal, data}`: the other peer's `data` object, verbatim.
    * `{:error, reason}`: the server rejected one of this client's messages.

  To the server (`encode/1`): `{:signal, data}`, `:bye`, `:ping`. The
  `data` of a signal is built with `offer/1`, `answer/1` and `candidate/1`.
  """

  @type ice_server :: %{
          required(:urls) => String.t() | [String.t()],
          optional(:username) => String.t(),
          optional(:credential) => String.t()
        }
  @type server_message ::
          {:welcome, :host | :guest, boolean(), [ice_server()]}
          | :peer_joined
          | {:peer_left, :bye | :disconnected}
          | :pong
          | {:signal, map()}
          | {:error, String.t()}
  @type client_message :: {:signal, map()} | :bye | :ping

  @spec encode(client_message()) :: String.t()
  def encode({:signal, data}) when is_map(data), do: JSON.encode!(%{type: "signal", data: data})
  def encode(:bye), do: JSON.encode!(%{type: "bye"})
  def encode(:ping), do: JSON.encode!(%{type: "ping"})

  @spec decode(String.t()) :: {:ok, server_message()} | {:error, term()}
  def decode(text) when is_binary(text) do
    case JSON.decode(text) do
      {:ok, %{} = message} -> from_json(message)
      {:ok, other} -> {:error, {:not_an_object, other}}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end

  # A Worker from before peer_present existed omits it: nobody was there.
  defp from_json(%{"type" => "welcome", "role" => role, "ice_servers" => servers} = message)
       when role in ["host", "guest"] and is_list(servers) do
    peer_present = Map.get(message, "peer_present", false)

    with true <- is_boolean(peer_present) || {:error, {:invalid_peer_present, peer_present}},
         {:ok, servers} <- ice_servers(servers),
         do: {:ok, {:welcome, role(role), peer_present, servers}}
  end

  defp from_json(%{"type" => "peer_joined"}), do: {:ok, :peer_joined}
  defp from_json(%{"type" => "peer_left", "reason" => "bye"}), do: {:ok, {:peer_left, :bye}}
  defp from_json(%{"type" => "peer_left"}), do: {:ok, {:peer_left, :disconnected}}
  defp from_json(%{"type" => "pong"}), do: {:ok, :pong}
  defp from_json(%{"type" => "signal", "data" => %{} = data}), do: {:ok, {:signal, data}}

  defp from_json(%{"type" => "error", "reason" => reason}) when is_binary(reason),
    do: {:ok, {:error, reason}}

  defp from_json(message), do: {:error, {:unknown_message, message}}

  defp role("host"), do: :host
  defp role("guest"), do: :guest

  defp ice_servers(servers) do
    case Enum.reject(servers, &ice_server?/1) do
      [] -> {:ok, Enum.map(servers, &ice_server/1)}
      [invalid | _] -> {:error, {:invalid_ice_server, invalid}}
    end
  end

  defp ice_server?(%{"urls" => urls}), do: is_binary(urls) or is_list(urls)
  defp ice_server?(_server), do: false

  # ex_webrtc reads atom keys; Cloudflare's list carries only these three.
  defp ice_server(server) do
    for {key, field} <- [username: "username", credential: "credential"],
        is_binary(server[field]),
        into: %{urls: server["urls"]},
        do: {key, server[field]}
  end

  @doc "A signal's data for an SDP offer (`MobWebrtc`'s description map)."
  @spec offer(map()) :: map()
  def offer(%{"type" => "offer"} = description),
    do: %{"kind" => "offer", "description" => description}

  @spec answer(map()) :: map()
  def answer(%{"type" => "answer"} = description),
    do: %{"kind" => "answer", "description" => description}

  @spec candidate(map()) :: map()
  def candidate(%{"candidate" => _} = candidate),
    do: %{"kind" => "candidate", "candidate" => candidate}
end
