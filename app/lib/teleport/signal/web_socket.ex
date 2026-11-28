defmodule Teleport.Signal.WebSocket do
  @moduledoc """
  `Teleport.Signal` over the Worker's WebSocket, from the device's BEAM:
  Mint and `Mint.WebSocket` over `:ssl` (or plain TCP for an `http://` dev
  server), verified against `Teleport.Certs`.

  The process sends `{"type":"ping"}` every 10 s, which the Durable Object
  answers without waking; a slot silent for 30 s counts as stale and the
  next connect to it evicts it. It
  doesn't reconnect: a dropped connection reaches the owner as
  `{:teleport_signal, pid, {:closed, reason}}` and the process stops.
  """

  @behaviour Teleport.Signal

  use GenServer

  require Logger

  alias Teleport.Signal.Message

  @ping_ms 10_000
  @timeout_ms 10_000

  @impl Teleport.Signal
  def create_room(base_url) do
    uri = URI.parse(base_url)

    with {:ok, conn} <- connect_http(uri, mode: :passive),
         {:ok, conn, ref} <-
           Mint.HTTP.request(conn, "POST", path(uri, "/rooms"), [{"content-length", "0"}], ""),
         {:ok, conn, %{status: status, body: body}} <- read_response(conn, ref, %{body: []}) do
      Mint.HTTP.close(conn)
      room_from_response(status, IO.iodata_to_binary(body))
    end
  end

  @impl Teleport.Signal
  def connect(base_url, code, owner),
    do: GenServer.start(__MODULE__, {URI.parse(base_url), code, owner})

  @impl Teleport.Signal
  def send_message(pid, message), do: GenServer.call(pid, {:send, message})

  @impl Teleport.Signal
  def close(pid) do
    GenServer.call(pid, :close)
  catch
    :exit, {:noproc, _} -> :ok
    :exit, {:normal, _} -> :ok
  end

  @impl GenServer
  def init({uri, code, owner}) do
    with {:ok, conn} <- connect_http(uri, []),
         {:ok, conn, ref} <-
           Mint.WebSocket.upgrade(ws_scheme(uri), conn, path(uri, "/rooms/#{code}/ws"), []),
         {:ok, conn, websocket, early} <- await_upgrade(conn, ref) do
      Process.monitor(owner)
      schedule_ping()
      state = %{conn: conn, ref: ref, websocket: websocket, owner: owner}
      {:ok, Enum.reduce(early, state, &handle_data/2)}
    else
      {:error, reason} -> {:stop, reason}
      {:error, _conn, reason} -> {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:send, message}, _from, state) do
    case send_frame(state, {:text, Message.encode(message)}) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, state, reason} -> {:stop, :normal, {:error, reason}, closed(state, reason)}
    end
  end

  def handle_call(:close, _from, state) do
    _ = send_frame(state, :close)
    Mint.HTTP.close(state.conn)
    {:stop, :normal, :ok, state}
  end

  @impl GenServer
  def handle_info(:ping, state) do
    schedule_ping()

    case send_frame(state, {:text, Message.encode(:ping)}) do
      {:ok, state} -> {:noreply, state}
      {:error, state, reason} -> {:stop, :normal, closed(state, reason)}
    end
  end

  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state) do
    _ = send_frame(state, :close)
    Mint.HTTP.close(state.conn)
    {:stop, :normal, state}
  end

  def handle_info(message, state) do
    case Mint.WebSocket.stream(state.conn, message) do
      {:ok, conn, responses} ->
        state = Enum.reduce(responses, %{state | conn: conn}, &handle_response/2)
        if state[:closed], do: {:stop, :normal, state}, else: {:noreply, state}

      {:error, conn, reason, _responses} ->
        {:stop, :normal, closed(%{state | conn: conn}, reason)}

      :unknown ->
        Logger.debug("[teleport] signal ignored #{inspect(message)}")
        {:noreply, state}
    end
  end

  defp handle_response({:data, ref, data}, %{ref: ref} = state), do: handle_data(data, state)
  defp handle_response(_response, state), do: state

  defp handle_data(data, state) do
    case Mint.WebSocket.decode(state.websocket, data) do
      {:ok, websocket, frames} -> Enum.reduce(frames, %{state | websocket: websocket}, &frame/2)
      {:error, websocket, reason} -> closed(%{state | websocket: websocket}, reason)
    end
  end

  defp frame({:text, text}, state) do
    case Message.decode(text) do
      {:ok, message} ->
        send(state.owner, {:teleport_signal, self(), message})

      {:error, reason} ->
        Logger.warning("[teleport] signal dropped an unreadable message: #{inspect(reason)}")
    end

    state
  end

  defp frame({:ping, data}, state) do
    case send_frame(state, {:pong, data}) do
      {:ok, state} -> state
      {:error, state, reason} -> closed(state, reason)
    end
  end

  defp frame({:close, code, reason}, state), do: closed(state, {:remote_close, code, reason})
  defp frame(_frame, state), do: state

  # Reports the end once; the caller stops the process.
  defp closed(%{closed: true} = state, _reason), do: state

  defp closed(state, reason) do
    Logger.info("[teleport] signaling closed: #{inspect(reason)}")
    send(state.owner, {:teleport_signal, self(), {:closed, reason}})
    Map.put(state, :closed, true)
  end

  defp send_frame(state, frame) do
    with {:ok, websocket, data} <- Mint.WebSocket.encode(state.websocket, frame),
         state = %{state | websocket: websocket},
         {:ok, conn} <- Mint.WebSocket.stream_request_body(state.conn, state.ref, data) do
      {:ok, %{state | conn: conn}}
    else
      {:error, %Mint.WebSocket{} = websocket, reason} ->
        {:error, %{state | websocket: websocket}, reason}

      {:error, conn, reason} ->
        {:error, %{state | conn: conn}, reason}
    end
  end

  defp schedule_ping, do: Process.send_after(self(), :ping, @ping_ms)

  defp await_upgrade(conn, ref), do: await_upgrade(conn, ref, %{data: []}, deadline())

  defp await_upgrade(conn, ref, acc, deadline) do
    receive do
      message ->
        case Mint.WebSocket.stream(conn, message) do
          {:ok, conn, responses} ->
            acc = Enum.reduce(responses, acc, &collect(&1, ref, &2))
            upgraded(conn, ref, acc, deadline)

          {:error, conn, reason, _responses} ->
            {:error, conn, reason}

          :unknown ->
            await_upgrade(conn, ref, acc, deadline)
        end
    after
      remaining(deadline) -> {:error, conn, :timeout}
    end
  end

  defp upgraded(conn, ref, %{done: true, status: 101} = acc, _deadline) do
    case Mint.WebSocket.new(conn, ref, 101, acc.headers) do
      {:ok, conn, websocket} -> {:ok, conn, websocket, Enum.reverse(acc.data)}
      {:error, conn, reason} -> {:error, conn, reason}
    end
  end

  defp upgraded(conn, _ref, %{done: true, status: status}, _deadline),
    do: {:error, conn, status_error(status)}

  defp upgraded(conn, ref, acc, deadline), do: await_upgrade(conn, ref, acc, deadline)

  defp collect({:status, ref, status}, ref, acc), do: Map.put(acc, :status, status)
  defp collect({:headers, ref, headers}, ref, acc), do: Map.put(acc, :headers, headers)
  defp collect({:data, ref, data}, ref, acc), do: %{acc | data: [data | acc.data]}
  defp collect({:done, ref}, ref, acc), do: Map.put(acc, :done, true)
  defp collect(_response, _ref, acc), do: acc

  defp status_error(404), do: :not_found
  defp status_error(409), do: :room_full
  defp status_error(429), do: :rate_limited
  defp status_error(status), do: {:http_status, status}

  defp read_response(conn, ref, acc), do: read_response(conn, ref, acc, deadline())

  defp read_response(conn, ref, acc, deadline) do
    case Mint.HTTP.recv(conn, 0, remaining(deadline)) do
      {:ok, conn, responses} ->
        acc = Enum.reduce(responses, acc, &collect_body(&1, ref, &2))
        if acc[:done], do: {:ok, conn, acc}, else: read_response(conn, ref, acc, deadline)

      {:error, conn, reason, _responses} ->
        Mint.HTTP.close(conn)
        {:error, reason}
    end
  end

  defp collect_body({:data, ref, data}, ref, acc), do: %{acc | body: [acc.body, data]}
  defp collect_body(response, ref, acc), do: collect(response, ref, acc)

  defp room_from_response(201, body) do
    case JSON.decode(body) do
      {:ok, %{"code" => code, "join_url" => join_url}}
      when is_binary(code) and is_binary(join_url) ->
        {:ok, %{code: code, join_url: join_url}}

      _ ->
        {:error, {:invalid_room, body}}
    end
  end

  defp room_from_response(status, _body), do: {:error, status_error(status)}

  defp connect_http(%URI{scheme: scheme, host: host, port: port}, opts)
       when scheme in ["http", "https"] and is_binary(host) do
    transport_opts =
      if scheme == "https",
        do: [cacerts: Teleport.Certs.cacerts(), timeout: @timeout_ms],
        else: [timeout: @timeout_ms]

    Mint.HTTP.connect(
      String.to_existing_atom(scheme),
      host,
      port,
      [protocols: [:http1], transport_opts: transport_opts] ++ opts
    )
  end

  defp connect_http(uri, _opts), do: {:error, {:invalid_signal_url, URI.to_string(uri)}}

  defp ws_scheme(%URI{scheme: "https"}), do: :wss
  defp ws_scheme(%URI{scheme: "http"}), do: :ws

  defp path(%URI{path: base}, path), do: String.trim_trailing(base || "", "/") <> path

  defp deadline, do: System.monotonic_time(:millisecond) + @timeout_ms
  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)
end
