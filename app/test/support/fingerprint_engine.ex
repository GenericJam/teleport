defmodule Teleport.FingerprintEngine do
  @moduledoc """
  `MobWebrtc.Engine.Fake` with a DTLS fingerprint in every description it
  creates (each connection its own, from the connection's pid), so a session
  on the host derives safety words as a device would.
  """

  @behaviour MobWebrtc.Engine

  alias MobWebrtc.Engine.Fake

  @doc "The fingerprint the descriptions of connection `pc` carry."
  def fingerprint(pc) do
    hex =
      :crypto.hash(:sha256, :erlang.term_to_binary(pc))
      |> Base.encode16()
      |> String.graphemes()
      |> Enum.chunk_every(2)
      |> Enum.map_join(":", &Enum.join/1)

    "sha-256 " <> hex
  end

  @impl true
  # Runs in the MobWebrtc.Peer, which keeps the options in its dictionary
  # (`engine_opts/1`): the fake has no codecs to pin.
  def start_link(opts) do
    Process.put(:engine_opts, opts)
    Fake.start_link(opts)
  end

  @doc "The options `MobWebrtc.start_peer/1` gave the engine of `peer`."
  def engine_opts(peer) do
    {:dictionary, dictionary} = Process.info(peer, :dictionary)
    Keyword.fetch!(dictionary, :engine_opts)
  end

  @impl true
  defdelegate add_track(pc, kind), to: Fake
  @impl true
  def create_offer(pc), do: with_fingerprint(pc, Fake.create_offer(pc))
  @impl true
  def create_answer(pc), do: with_fingerprint(pc, Fake.create_answer(pc))
  @impl true
  defdelegate set_local_description(pc, description), to: Fake
  @impl true
  defdelegate set_remote_description(pc, description), to: Fake
  @impl true
  defdelegate add_ice_candidate(pc, candidate), to: Fake
  @impl true
  defdelegate send_rtp(pc, track, packet), to: Fake
  @impl true
  defdelegate get_stats(pc), to: Fake
  @impl true
  defdelegate request_keyframe(pc, track), to: Fake
  @impl true
  defdelegate close(pc), to: Fake
  @impl true
  defdelegate local_description(pc), to: Fake
  @impl true
  defdelegate create_data_channel(pc, label, opts), to: Fake
  @impl true
  defdelegate send_data(pc, ref, data, type), to: Fake
  @impl true
  defdelegate event(message), to: Fake

  defp with_fingerprint(pc, {:ok, %{"sdp" => sdp} = description}),
    do: {:ok, %{description | "sdp" => sdp <> "\r\na=fingerprint:#{fingerprint(pc)}\r\n"}}

  defp with_fingerprint(_pc, error), do: error
end
