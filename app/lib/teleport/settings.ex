defmodule Teleport.Settings do
  @moduledoc """
  What Teleport keeps on this phone, in `Mob.State` (never sent anywhere):
  the display name sent in `hello`, the recent peers list, and, only when
  "Keep chat history" is on, each peer's recent messages.

  Every kept conversation lives under the one `:history` key (a map by peer
  name), so turning history off or clearing recent peers deletes all of it,
  including peers that already fell off the recent list.

  `Mob.State` writes into the app's documents directory, which iOS backs up
  to iCloud; `exclude_from_backup/2` keeps the store on the phone, as the
  settings screen promises. The app calls it at every launch.
  """

  require Logger

  @max_recent 10
  @max_history 200

  @spec name() :: String.t()
  def name, do: Mob.State.get(:display_name, "")

  @spec put_name(String.t()) :: :ok
  def put_name(name),
    do: Mob.State.put(:display_name, name |> String.trim() |> String.slice(0, 40))

  @spec keep_history?() :: boolean()
  def keep_history?, do: Mob.State.get(:keep_history, false)

  @doc "Turning history off deletes every kept conversation."
  @spec put_keep_history(boolean()) :: :ok
  def put_keep_history(true), do: Mob.State.put(:keep_history, true)

  def put_keep_history(false) do
    Mob.State.delete(:history)
    Mob.State.put(:keep_history, false)
  end

  @doc "Peers this phone verified, newest first: `%{name, last_session}` (unix seconds)."
  @spec recent_peers() :: [%{name: String.t(), last_session: integer()}]
  def recent_peers, do: Mob.State.get(:recent_peers, [])

  @doc "Puts `name` first; a peer pushed off the list takes its history with it."
  @spec remember_peer(String.t()) :: :ok
  def remember_peer(name) do
    peer = %{name: name, last_session: System.os_time(:second)}

    {kept, evicted} =
      Enum.split([peer | Enum.reject(recent_peers(), &(&1.name == name))], @max_recent)

    if evicted != [],
      do: Mob.State.put(:history, Map.drop(histories(), Enum.map(evicted, & &1.name)))

    Mob.State.put(:recent_peers, kept)
  end

  @spec clear_recent_peers() :: :ok
  def clear_recent_peers do
    Mob.State.delete(:history)
    Mob.State.put(:recent_peers, [])
  end

  @doc "The messages kept for `peer_name` (empty unless history is on)."
  @spec history(String.t()) :: [map()]
  def history(peer_name) do
    if keep_history?(), do: Map.get(histories(), peer_name, []), else: []
  end

  @spec put_history(String.t(), [map()]) :: :ok
  def put_history(peer_name, messages) do
    if keep_history?(),
      do:
        Mob.State.put(
          :history,
          Map.put(histories(), peer_name, Enum.take(messages, -@max_history))
        ),
      else: :ok
  end

  defp histories, do: Mob.State.get(:history, %{})

  @doc """
  Marks `data_dir` (the app's `MOB_DATA_DIR`, where `Mob.State` and the repo
  write) as excluded from iCloud and device backups. On a directory the flag
  covers everything beneath it, files created later included. A failure is
  logged: the store then stays backed up. `nil` (no device) does nothing.
  """
  @spec exclude_from_backup(String.t() | nil, module()) :: :ok | {:error, term()}
  def exclude_from_backup(data_dir, nif \\ :mob_nif)
  def exclude_from_backup(nil, _nif), do: :ok

  def exclude_from_backup(data_dir, nif) do
    case Mob.Storage.exclude_from_backup(data_dir, nif) do
      :ok ->
        :ok

      error ->
        Logger.warning("[teleport] #{data_dir} stays in backups: #{inspect(error)}")
        error
    end
  end
end
