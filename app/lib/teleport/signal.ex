defmodule Teleport.Signal do
  @moduledoc """
  What `Teleport.Call` needs from signaling (docs/contracts.md §1): create a
  room, join it, exchange `Teleport.Signal.Message`s.

  `connect/3` starts a process for the room's WebSocket that reports to
  `owner` as `{:teleport_signal, pid, message}`, where `message` is a
  `t:Teleport.Signal.Message.server_message/0` or `{:closed, reason}` when
  the connection ends (the process stops then). The process stops when
  `owner` exits.

  `Teleport.Signal.WebSocket` is the implementation; tests use a fake.
  """

  alias Teleport.Signal.Message

  @type room :: %{code: String.t(), join_url: String.t()}

  @doc "`POST /rooms`: a new code and the link that joins it."
  @callback create_room(base_url :: String.t()) :: {:ok, room()} | {:error, term()}

  @doc """
  Opens `GET /rooms/<code>/ws`. `{:error, :not_found}` for an unknown or
  expired code, `{:error, :room_full}` when two peers are already in it.
  """
  @callback connect(base_url :: String.t(), code :: String.t(), owner :: pid()) ::
              {:ok, pid()} | {:error, term()}

  @callback send_message(pid(), Message.client_message()) :: :ok | {:error, term()}

  @doc "Closes the connection and stops the process."
  @callback close(pid()) :: :ok
end
