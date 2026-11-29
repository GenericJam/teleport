defmodule Teleport.Camera do
  @moduledoc """
  The camera a video call sends from: `mob_camera`'s video stream (camera →
  hardware H264 encoder → one Annex-B access unit per frame, SPS and PPS in
  every keyframe) and its self-view, `MobCamera.PreviewView`.

  The stream's frames go to the process that started it, as
  `{:camera, :video_frame, %{bytes: binary, keyframe: boolean, timestamp_ms: integer, ...}}`,
  and a failure as `{:camera, :video_error, reason}`; `Teleport.Session`
  sends each frame with `MobWebrtc.send_h264/4`.

  This module is the behaviour `Teleport.Session` calls (its `:camera`
  option; the host tests pass a fake) and the device's implementation of it.
  """

  @behaviour __MODULE__

  @callback start_video_stream(keyword()) :: :ok | {:error, term()}
  @callback set_video_facing(:front | :back) :: :ok | {:error, term()}
  @callback request_keyframe() :: :ok
  @callback stop_video_stream() :: :ok | {:error, :stopping}
  @callback video_stats() :: map()

  @impl true
  defdelegate start_video_stream(opts), to: MobCamera
  @impl true
  defdelegate set_video_facing(facing), to: MobCamera
  @impl true
  defdelegate request_keyframe, to: MobCamera
  @impl true
  defdelegate stop_video_stream, to: MobCamera
  @impl true
  defdelegate video_stats, to: MobCamera

  @doc """
  The self-view: the running stream's camera, aspect-fill, mirrored for the
  front camera. Options: `:id` (atom), `:width`, `:height`.
  """
  @spec preview_view(keyword()) :: map()
  defdelegate preview_view(opts), to: MobCamera
end
