defmodule Service.Shell.RouterExitTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias Service.Shell.Router

  defp ctx(ledger) do
    {:ok, device} = StringIO.open("")
    {%{ledger: ledger, metrics: nil, lifecycle: nil, logs: device, call_timeout: 50}, device}
  end

  defp assert_unavailable(conn, device) do
    assert conn.status == 503
    assert {"content-type", "application/json; charset=utf-8"} in conn.resp_headers
    assert conn.resp_body == ~s({"error":"unavailable"})
    {_in, log} = StringIO.contents(device)
    assert log =~ ~s("msg":"ledger unavailable")
  end

  test "a writer that is not running (it is restarting) answers 503 with a JSON body and a log line" do
    {ctx, device} = ctx(:no_such_writer_for_test)
    conn = Router.call(conn(:post, "/deposit?id=a&amount=1"), ctx)
    assert_unavailable(conn, device)
    {ctx, device} = ctx(:no_such_writer_for_test)
    assert_unavailable(Router.call(conn(:get, "/balance"), ctx), device)
  end

  test "a writer that does not answer in time answers 503 with a JSON body and a log line" do
    pid = spawn_link(fn -> receive do: (:never -> :ok) end)
    Process.register(pid, :silent_writer_for_test)
    {ctx, device} = ctx(:silent_writer_for_test)
    conn = Router.call(conn(:post, "/deposit?id=a&amount=1"), ctx)
    assert_unavailable(conn, device)
  end
end
