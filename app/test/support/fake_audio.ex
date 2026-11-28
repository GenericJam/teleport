defmodule Teleport.FakeAudio do
  @moduledoc """
  Stands in for `MobWebrtc.Audio` (whose NIF only loads on a device): one
  per node, registered like the real one, remembering the options it was
  started with and whether it is muted.
  """

  use Agent

  def start_link(opts),
    do: Agent.start_link(fn -> %{opts: opts, muted: !!opts[:muted]} end, name: __MODULE__)

  def set_muted(audio, muted), do: Agent.update(audio, &%{&1 | muted: muted})

  def stats(audio) do
    muted = Agent.get(audio, & &1.muted)
    %{rtp_sent: 50, rtp_received: 49, decoded_packets: 49, played_frames: 48_000, muted: muted}
  end

  @doc "The running instance's options and mute state, or nil."
  def state do
    case Process.whereis(__MODULE__) do
      nil -> nil
      audio -> Agent.get(audio, & &1)
    end
  end
end
