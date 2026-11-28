defmodule Teleport.SafetyWords do
  @moduledoc """
  Four words both people read aloud to confirm nobody sits between them.

  Each side's DTLS certificate fingerprint is in its SDP. A man in the
  middle terminates DTLS twice, so each phone would see a different remote
  fingerprint and the words would differ. Derivation (the handoff's
  PROTOCOL §5):

      input  = "teleport-sas-v1|" <> Enum.join(Enum.sort([fp_a, fp_b]), "|")
      digest = SHA-256(input)
      words  = first 44 bits → 4 × 11-bit indices → BIP-39 English list

  A fingerprint is the `a=fingerprint:` value normalised to a lower-case
  algorithm and upper-case hex (`"sha-256 AB:CD:…"`). The wordlist
  (`bip39_english.txt` beside this file, 2048 words) is compiled in, so the
  app ships it and never fetches it.
  """

  @wordlist Path.join(__DIR__, "bip39_english.txt")
  @external_resource @wordlist
  @words @wordlist |> File.read!() |> String.split("\n", trim: true) |> List.to_tuple()

  if tuple_size(@words) != 2048, do: raise("#{@wordlist} must hold the 2048 BIP-39 words")

  @doc "The four words for two fingerprints (order doesn't matter)."
  @spec words(String.t(), String.t()) :: [String.t()]
  def words(fingerprint_a, fingerprint_b) do
    input = "teleport-sas-v1|" <> Enum.join(Enum.sort([fingerprint_a, fingerprint_b]), "|")
    <<a::11, b::11, c::11, d::11, _::bitstring>> = :crypto.hash(:sha256, input)
    Enum.map([a, b, c, d], &elem(@words, &1))
  end

  @doc """
  The words for a local and a remote SDP, or `:error` when either has no
  fingerprint.
  """
  @spec from_sdp(String.t(), String.t()) :: {:ok, [String.t()]} | :error
  def from_sdp(local_sdp, remote_sdp) do
    with {:ok, local} <- fingerprint(local_sdp),
         {:ok, remote} <- fingerprint(remote_sdp),
         do: {:ok, words(local, remote)}
  end

  @doc "The first `a=fingerprint:` in an SDP, normalised."
  @spec fingerprint(String.t()) :: {:ok, String.t()} | :error
  def fingerprint(sdp) when is_binary(sdp) do
    case Regex.run(~r/^a=fingerprint:(\S+) ([0-9A-Fa-f:]+)\s*$/m, sdp) do
      [_, algorithm, hex] -> {:ok, String.downcase(algorithm) <> " " <> String.upcase(hex)}
      nil -> :error
    end
  end
end
