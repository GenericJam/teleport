defmodule Teleport.Wire do
  @moduledoc """
  The `"tp"` data channel's messages (docs/contracts.md §2): one UTF-8 JSON
  object each, between the two phones only.

    * `{:hello, name, app}`: sent once when the channel opens.
    * `{:msg, id, text, ts}`: a chat message (`text` ≤ 4,000 characters,
      `ts` unix ms).
    * `{:ack, id}`: message `id` arrived; its sender shows "Delivered".
    * `{:call, action}`: `:start_voice`, `:accept`, `:decline` or `:end`.
    * `{:media, muted, camera}`: the sender's microphone is (un)muted and
      its camera is on or off. `camera` is absent from an app that predates
      video, which never sends video: it decodes as `false`.
    * `:bye`: the sender is leaving.

  `decode/1` answers `:ignore` for a `type` it doesn't know, so a newer app
  can add messages without breaking this one.
  """

  @max_text 4_000
  @actions %{
    "start-voice" => :start_voice,
    "accept" => :accept,
    "decline" => :decline,
    "end" => :end
  }

  @type action :: :start_voice | :accept | :decline | :end
  @type t ::
          {:hello, String.t(), String.t()}
          | {:msg, String.t(), String.t(), integer()}
          | {:ack, String.t()}
          | {:call, action()}
          | {:media, boolean(), boolean()}
          | :bye

  @doc "The longest chat message, in characters."
  def max_text, do: @max_text

  @spec encode(t()) :: String.t()
  def encode({:hello, name, app}), do: JSON.encode!(%{type: "hello", name: name, app: app})

  def encode({:msg, id, text, ts}) when is_binary(text),
    do: JSON.encode!(%{type: "msg", id: id, text: text, ts: ts})

  def encode({:ack, id}), do: JSON.encode!(%{type: "ack", id: id})

  def encode({:call, action}) do
    {wire, ^action} = Enum.find(@actions, fn {_wire, atom} -> atom == action end)
    JSON.encode!(%{type: "call", action: wire})
  end

  def encode({:media, muted, camera}) when is_boolean(muted) and is_boolean(camera),
    do: JSON.encode!(%{type: "media", muted: muted, camera: camera})

  def encode(:bye), do: JSON.encode!(%{type: "bye"})

  @spec decode(binary()) :: {:ok, t()} | :ignore | {:error, term()}
  def decode(data) when is_binary(data) do
    case JSON.decode(data) do
      {:ok, %{"type" => type} = message} when is_binary(type) -> from_json(type, message)
      {:ok, other} -> {:error, {:not_a_message, other}}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end

  # `app` is optional; anything but a string is a malformed hello, not a crash.
  defp from_json("hello", %{"name" => name} = message)
       when is_binary(name) and
              (not is_map_key(message, "app") or is_binary(:erlang.map_get("app", message))),
       do: {:ok, {:hello, String.slice(name, 0, 64), Map.get(message, "app", "")}}

  defp from_json("msg", %{"id" => id, "text" => text, "ts" => ts})
       when is_binary(id) and is_binary(text) and is_integer(ts),
       do: {:ok, {:msg, id, String.slice(text, 0, @max_text), ts}}

  defp from_json("ack", %{"id" => id}) when is_binary(id), do: {:ok, {:ack, id}}

  defp from_json("call", %{"action" => action}) when is_map_key(@actions, action),
    do: {:ok, {:call, Map.fetch!(@actions, action)}}

  defp from_json("media", %{"muted" => muted} = message)
       when is_boolean(muted) and
              (not is_map_key(message, "camera") or
                 is_boolean(:erlang.map_get("camera", message))),
       do: {:ok, {:media, muted, Map.get(message, "camera", false)}}

  defp from_json("bye", _message), do: {:ok, :bye}

  defp from_json(type, message) when type in ~w(hello msg ack call media),
    do: {:error, {:invalid, message}}

  defp from_json(_type, _message), do: :ignore
end
