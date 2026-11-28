defmodule Teleport.Format do
  @moduledoc "Short human-readable times, as the mockups write them."

  @doc """
  How long ago a unix time (seconds) was: "just now", "5 minutes ago",
  "2 days ago", "1 week ago".
  """
  @spec ago(integer(), integer()) :: String.t()
  def ago(then, now \\ System.os_time(:second)) do
    seconds = max(now - then, 0)

    cond do
      seconds < 60 -> "just now"
      seconds < 3_600 -> count(div(seconds, 60), "minute")
      seconds < 86_400 -> count(div(seconds, 3_600), "hour")
      seconds < 7 * 86_400 -> count(div(seconds, 86_400), "day")
      true -> count(div(seconds, 7 * 86_400), "week")
    end
  end

  defp count(1, unit), do: "1 #{unit} ago"
  defp count(n, unit), do: "#{n} #{unit}s ago"

  @doc "A call's length as `mm:ss` (or `h:mm:ss` past an hour)."
  @spec duration(non_neg_integer()) :: String.t()
  def duration(ms) do
    total = div(ms, 1000)
    {h, m, s} = {div(total, 3600), div(rem(total, 3600), 60), rem(total, 60)}
    mm_ss = pad(m) <> ":" <> pad(s)
    if h > 0, do: "#{h}:" <> mm_ss, else: mm_ss
  end

  @doc "The local wall-clock time of a unix-ms timestamp, `HH:MM`."
  @spec clock(integer()) :: String.t()
  def clock(ts_ms) do
    {{_, _, _}, {h, m, _}} =
      ts_ms
      |> div(1000)
      |> Kernel.+(62_167_219_200)
      |> :calendar.gregorian_seconds_to_datetime()
      |> :calendar.universal_time_to_local_time()

    pad(h) <> ":" <> pad(m)
  end

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  @doc ~S|"Maya's", "James'" — and "your contact's" with no name.|
  @spec possessive(String.t() | nil) :: String.t()
  def possessive(name) when name in [nil, ""], do: "your contact's"
  def possessive(name), do: if(String.ends_with?(name, "s"), do: name <> "'", else: name <> "'s")

  @doc "The name to show for a peer that may not have sent one."
  @spec peer_name(String.t() | nil) :: String.t()
  def peer_name(name) when name in [nil, ""], do: "Your contact"
  def peer_name(name), do: name
end
