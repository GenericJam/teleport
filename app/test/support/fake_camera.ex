defmodule Teleport.FakeCamera do
  @moduledoc """
  Stands in for `Teleport.Camera` (whose NIF only loads on a device): a
  stream is an Agent, linked to the process that started it like the real
  stream's frames are sent to it, remembering the options, the facing, the
  keyframe requests and that process, so a test can play the encoder with
  `frame/3`. `state/0` is nil when no stream runs. `stop_with/1` sets what
  stopping the running stream answers (`:ok`, or the Android
  `{:error, :stopping}` of a teardown over 5 s).
  """

  @behaviour Teleport.Camera

  @impl true
  def start_video_stream(opts) do
    owner = self()

    {:ok, _stream} =
      Agent.start_link(
        fn ->
          %{opts: opts, facing: opts[:facing], keyframe_requests: 0, owner: owner, stop: :ok}
        end,
        name: __MODULE__
      )

    :ok
  end

  @impl true
  def set_video_facing(facing) do
    case Process.whereis(__MODULE__) do
      nil -> {:error, :not_running}
      stream -> Agent.update(stream, &%{&1 | facing: facing})
    end
  end

  @impl true
  def request_keyframe do
    if stream = Process.whereis(__MODULE__),
      do: Agent.update(stream, &%{&1 | keyframe_requests: &1.keyframe_requests + 1})

    :ok
  end

  @impl true
  def stop_video_stream do
    case Process.whereis(__MODULE__) do
      nil ->
        :ok

      stream ->
        result = Agent.get(stream, & &1.stop)
        Agent.stop(stream)
        result
    end
  end

  @doc "What stopping the running stream will answer."
  def stop_with(result), do: Agent.update(__MODULE__, &%{&1 | stop: result})

  @impl true
  def video_stats do
    %{running: Process.whereis(__MODULE__) != nil, frames_encoded: 48, keyframes: 1}
  end

  @doc "The running stream's options, facing, keyframe requests and owner, or nil."
  def state do
    case Process.whereis(__MODULE__) do
      nil -> nil
      stream -> Agent.get(stream, & &1)
    end
  end

  @doc "Sends the stream's owner one encoded frame, as the camera would."
  def frame(bytes, keyframe, timestamp_ms) do
    %{owner: owner} = state()

    send(
      owner,
      {:camera, :video_frame,
       %{bytes: bytes, keyframe: keyframe, width: 480, height: 640, timestamp_ms: timestamp_ms}}
    )

    :ok
  end
end
