defmodule Teleport.FakeSignal do
  @moduledoc """
  `Teleport.Signal` without a network, played by a test.

  `url/2` makes a signal URL that routes to a test process: it gets
  `{:fake_signal, pid, {:connected, code}}`, `{:fake_signal, pid, {:sent,
  message}}` and `{:fake_signal, pid, :closed}`, and plays the server with
  `push/2`. `create_room/1` always makes room `K7Q2MX`; `connect/3` to code
  `ZZZZZZ` answers `{:error, :not_found}`. `delay: ms` makes room creation
  and connecting take that long, like a slow network. `hold: true` keeps
  `connect/3` from returning, once its signal is up, until the test sends
  `:release` to the connecting process, named in `{:fake_signal, pid,
  {:held, connecting}}`.
  """

  @behaviour Teleport.Signal

  use GenServer

  @code "K7Q2MX"

  @doc "A signal URL whose connections report to `test`."
  @spec url(pid(), keyword()) :: String.t()
  def url(test, opts \\ []),
    do: "fake://" <> Base.url_encode64(:erlang.term_to_binary({test, opts}))

  @doc "Delivers `message` to the call as if the server sent it."
  @spec push(pid(), term()) :: :ok
  def push(signal, message), do: GenServer.call(signal, {:push, message})

  @impl Teleport.Signal
  def create_room(url) do
    {_test, opts} = decode(url)
    Process.sleep(Keyword.get(opts, :delay, 0))
    {:ok, %{code: @code, join_url: "https://teleport.test/j/#{@code}"}}
  end

  @impl Teleport.Signal
  def connect(_url, "ZZZZZZ", _owner), do: {:error, :not_found}

  def connect(url, code, owner) do
    {test, opts} = decode(url)
    Process.sleep(Keyword.get(opts, :delay, 0))
    {:ok, signal} = GenServer.start(__MODULE__, {test, code, owner, opts})

    if opts[:hold] do
      send(test, {:fake_signal, signal, {:held, self()}})

      receive do
        :release -> :ok
      end
    end

    {:ok, signal}
  end

  defp decode("fake://" <> data), do: data |> Base.url_decode64!() |> :erlang.binary_to_term()

  @impl Teleport.Signal
  def send_message(signal, message), do: GenServer.call(signal, {:send, message})

  @impl Teleport.Signal
  def close(signal), do: GenServer.stop(signal)

  @impl GenServer
  # `greet: message` sends it to the owner from init, before connect/3 has
  # returned, as the real socket does with the server's welcome.
  def init({test, code, owner, opts}) do
    if greeting = opts[:greet], do: send(owner, {:teleport_signal, self(), greeting})
    send(test, {:fake_signal, self(), {:connected, code}})
    {:ok, %{test: test, owner: owner}}
  end

  @impl GenServer
  def handle_call({:push, message}, _from, state) do
    send(state.owner, {:teleport_signal, self(), message})
    {:reply, :ok, state}
  end

  def handle_call({:send, message}, _from, state) do
    send(state.test, {:fake_signal, self(), {:sent, message}})
    {:reply, :ok, state}
  end

  @impl GenServer
  def terminate(_reason, state), do: send(state.test, {:fake_signal, self(), :closed})
end
