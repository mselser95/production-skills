defmodule Service.Shell.ShutdownTest do
  use ExUnit.Case, async: true

  alias Service.Shell.{Config, Server}
  alias Service.TestHttp

  defmodule SlowStore do
    @behaviour Service.Orchestration.EventStore

    @impl true
    def events(_test_pid), do: []

    @impl true
    def append(test_pid, _event) do
      send(test_pid, {:in_flight, self()})

      receive do
        :release -> :ok
      after
        5000 -> {:error, :never_released}
      end
    end
  end

  test "a request in flight across shutdown completes, readiness drops first, new connections are refused" do
    {:ok, config} = Config.from(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0", "SVC_SHUTDOWN_MILLIS" => "4000"})
    {:ok, device} = StringIO.open("")
    {:ok, sup} = Server.start_link(config, prefix: :shutdown_t, logs: device, store: {SlowStore, self()})
    port = Server.port(sup)

    socket = TestHttp.send_only(port, "POST", "/deposit?id=a&amount=1")
    assert_receive {:in_flight, writer}, 2000

    Server.drain(config, sup)
    assert %{status: 503} = TestHttp.request(port, "GET", "/readyz")

    stopper = Task.async(fn -> Supervisor.stop(sup, :normal, 10_000) end)
    refute Task.yield(stopper, 300)
    send(writer, :release)

    assert %{status: 200, body: "applied\n"} = TestHttp.finish(socket)
    assert :ok = Task.await(stopper, 10_000)
    assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", port, [], 1000)
  end
end
