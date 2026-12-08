defmodule Service.Shell.ConfigTest do
  use ExUnit.Case, async: true

  alias Service.Shell.Config

  test "defaults and overrides" do
    assert {:ok, c} = Config.from(%{})
    assert %{host: {127, 0, 0, 1}, port: 8080, revision: "dev", drain_millis: 2000, shutdown_millis: 10_000} = c
    assert c.idempotency_window == 100_000

    assert {:ok, c} =
             Config.from(%{
               "SVC_HOST" => "0.0.0.0",
               "SVC_PORT" => "0",
               "SVC_REVISION" => "r1",
               "SVC_DRAIN_MILLIS" => "5"
             })

    assert %{host: {0, 0, 0, 0}, port: 0, revision: "r1", drain_millis: 5} = c
  end

  test "the error names the variable and never the value" do
    assert {:error, msg} = Config.from(%{"SVC_PORT" => "secret-token-123"})
    assert msg =~ "SVC_PORT"
    refute msg =~ "secret-token-123"
    assert {:error, msg} = Config.from(%{"SVC_HOST" => "not-an-ip-secret"})
    assert msg =~ "SVC_HOST"
    refute msg =~ "not-an-ip-secret"
    assert {:error, _} = Config.from(%{"SVC_PORT" => "80x"})
    assert {:error, _} = Config.from(%{"SVC_PORT" => "65536"})
    assert {:error, _} = Config.from(%{"SVC_PORT" => ""})
  end

  test "a drain not shorter than the shutdown timeout is refused" do
    assert {:error, msg} = Config.from(%{"SVC_DRAIN_MILLIS" => "5000", "SVC_SHUTDOWN_MILLIS" => "5000"})
    assert msg =~ "SVC_DRAIN_MILLIS"
    assert {:ok, _} = Config.from(%{"SVC_DRAIN_MILLIS" => "4999", "SVC_SHUTDOWN_MILLIS" => "5000"})
  end

  test "the call timeout has a default and a bound, and its error never echoes the value" do
    assert {:ok, %{call_timeout_millis: 5000}} = Config.from(%{})
    assert {:ok, %{call_timeout_millis: 100}} = Config.from(%{"SVC_CALL_TIMEOUT_MILLIS" => "100"})
    assert {:ok, %{call_timeout_millis: 60_000}} = Config.from(%{"SVC_CALL_TIMEOUT_MILLIS" => "60000"})
    assert {:error, msg} = Config.from(%{"SVC_CALL_TIMEOUT_MILLIS" => "99"})
    assert msg =~ "SVC_CALL_TIMEOUT_MILLIS"
    assert {:error, msg} = Config.from(%{"SVC_CALL_TIMEOUT_MILLIS" => "soon-secret"})
    refute msg =~ "soon-secret"
  end

  test "an unset environment is not an error" do
    assert {:ok, _} = Config.from(%{})
  end

  test "the idempotency window has a default and a bound" do
    assert {:ok, %{idempotency_window: 100_000}} = Config.from(%{})
    assert {:ok, %{idempotency_window: 1}} = Config.from(%{"SVC_IDEMPOTENCY_WINDOW" => "1"})
    assert {:ok, %{idempotency_window: 1_000_000}} = Config.from(%{"SVC_IDEMPOTENCY_WINDOW" => "1000000"})
    assert {:error, msg} = Config.from(%{"SVC_IDEMPOTENCY_WINDOW" => "1000001"})
    assert msg =~ "SVC_IDEMPOTENCY_WINDOW"
    assert {:error, _} = Config.from(%{"SVC_IDEMPOTENCY_WINDOW" => "0"})
  end
end
