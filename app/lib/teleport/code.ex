defmodule Teleport.Code do
  @moduledoc """
  Call codes: six characters from an alphabet without the look-alikes
  0/O/1/I/L. People type them, paste them, or paste the whole invite
  (`https://…/j/CODE`, `teleport://join/CODE`, or the share message that
  carries one); input is case-insensitive, as on the server.
  """

  @alphabet ~c"23456789ABCDEFGHJKMNPQRSTUVWXYZ"
  @length 6

  @doc "How many characters a code has."
  def code_length, do: @length

  @doc """
  The code in `input`: a bare code, a join link or a message containing one.

      iex> Teleport.Code.parse(" k7q2mx ")
      {:ok, "K7Q2MX"}
      iex> Teleport.Code.parse("Join my Teleport call: https://teleport.example.dev/j/K7Q2MX (code K7Q2MX)")
      {:ok, "K7Q2MX"}
      iex> Teleport.Code.parse("K7Q2M0")
      :error
  """
  @spec parse(String.t()) :: {:ok, String.t()} | :error
  def parse(input) when is_binary(input) do
    input = String.trim(input)

    case Regex.run(~r"(?:teleport://join/|/j/)([0-9A-Za-z]{6})(?![0-9A-Za-z])", input) do
      [_, code] -> normalize(code)
      nil -> normalize(input)
    end
  end

  @doc """
  The code a `teleport://join/CODE` link asks to join. Any app on the device
  can open such a link, so anything else is `:error`.

      iex> Teleport.Code.from_link("teleport://join/k7q2mx")
      {:ok, "K7Q2MX"}
      iex> Teleport.Code.from_link("teleport://settings")
      :error
  """
  @spec from_link(String.t()) :: {:ok, String.t()} | :error
  def from_link(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "teleport", host: "join", path: "/" <> code} -> normalize(code)
      _ -> :error
    end
  end

  defp normalize(input) do
    code = String.upcase(input)

    if byte_size(code) == @length and Enum.all?(String.to_charlist(code), &(&1 in @alphabet)),
      do: {:ok, code},
      else: :error
  end
end
