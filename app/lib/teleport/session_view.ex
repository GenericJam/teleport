defmodule Teleport.SessionView do
  @moduledoc """
  How screens show the session: they subscribe on mount and copy each
  `Teleport.Session` snapshot into assigns, so `Mob.Test.assigns/1` reads
  the whole pairing (status, role, code, peer name, safety words, messages
  with their delivered flags, call state, microphone) on any session screen.
  """

  alias Mob.Socket
  alias Teleport.Session

  @empty %{
    session: nil,
    status: :none,
    role: nil,
    code: nil,
    join_url: nil,
    signaling: :closed,
    channel: :closed,
    my_name: "",
    peer_name: nil,
    safety_words: nil,
    route: nil,
    messages: [],
    call: :idle,
    call_started_at: nil,
    mic: :unknown,
    muted: false,
    peer_muted: false,
    audio: nil,
    notice: nil,
    error: nil,
    verified: false,
    connection: nil
  }

  @doc "Subscribes the screen to the running session (if any) and assigns its state."
  @spec subscribe(Socket.t()) :: Socket.t()
  def subscribe(socket) do
    socket = Socket.assign(socket, @empty)

    case Session.whereis() do
      nil -> socket
      pid -> subscribe(socket, pid)
    end
  end

  defp subscribe(socket, pid) do
    case Session.subscribe(pid) do
      {:ok, snapshot} -> assign_snapshot(Socket.assign(socket, :session, pid), snapshot)
      {:error, :no_session} -> socket
    end
  end

  @doc "Subscribes to a session the screen just started."
  @spec follow(Socket.t(), pid()) :: Socket.t()
  def follow(socket, pid), do: socket |> Socket.assign(@empty) |> subscribe(pid)

  @doc "The assigns of no session, for a screen that hasn't started one yet."
  @spec blank(Socket.t()) :: Socket.t()
  def blank(socket), do: Socket.assign(socket, @empty)

  @spec assign_snapshot(Socket.t(), map()) :: Socket.t()
  def assign_snapshot(socket, snapshot), do: Socket.assign(socket, snapshot)
end
