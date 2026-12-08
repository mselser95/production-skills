defmodule Service.Shell.Config do
  @moduledoc """
  The ONLY place the process environment is read. A bad value names the variable and never echoes the rejected value.
  """

  @enforce_keys [:host, :port, :revision, :drain_millis, :shutdown_millis, :idempotency_window, :call_timeout_millis]
  defstruct [:host, :port, :revision, :drain_millis, :shutdown_millis, :idempotency_window, :call_timeout_millis]

  @type t :: %__MODULE__{
          host: :inet.ip_address(),
          port: 0..65_535,
          revision: String.t(),
          drain_millis: non_neg_integer(),
          shutdown_millis: pos_integer(),
          idempotency_window: pos_integer(),
          call_timeout_millis: pos_integer()
        }

  @env_host "SVC_HOST"
  @env_port "SVC_PORT"
  @env_revision "SVC_REVISION"
  @env_drain "SVC_DRAIN_MILLIS"
  @env_shutdown "SVC_SHUTDOWN_MILLIS"
  @env_window "SVC_IDEMPOTENCY_WINDOW"
  @env_call_timeout "SVC_CALL_TIMEOUT_MILLIS"

  @doc "Reads the real process environment: the single call site of System.get_env in this service."
  @spec from_environment() :: {:ok, t()} | {:error, String.t()}
  def from_environment, do: from(System.get_env())

  @spec from(%{optional(String.t()) => String.t()}) :: {:ok, t()} | {:error, String.t()}
  def from(env) when is_map(env) do
    with {:ok, host} <- host(env),
         {:ok, port} <- int_in(env, @env_port, 8080, 0, 65_535),
         {:ok, drain} <- int_in(env, @env_drain, 2000, 0, 60_000),
         {:ok, shutdown} <- int_in(env, @env_shutdown, 10_000, 1000, 120_000),
         :ok <- drain_before_shutdown(drain, shutdown),
         {:ok, window} <- int_in(env, @env_window, 100_000, 1, 1_000_000),
         {:ok, call_timeout} <- int_in(env, @env_call_timeout, 5000, 100, 60_000) do
      {:ok,
       %__MODULE__{
         host: host,
         port: port,
         revision: Map.get(env, @env_revision, "dev"),
         drain_millis: drain,
         shutdown_millis: shutdown,
         idempotency_window: window,
         call_timeout_millis: call_timeout
       }}
    end
  end

  defp drain_before_shutdown(drain, shutdown) when drain < shutdown, do: :ok
  defp drain_before_shutdown(_drain, _shutdown), do: {:error, "#{@env_drain} must be shorter than #{@env_shutdown}"}

  defp host(env) do
    case :inet.parse_address(String.to_charlist(Map.get(env, @env_host, "127.0.0.1"))) do
      {:ok, ip} -> {:ok, ip}
      {:error, _reason} -> {:error, "#{@env_host} must be an IP address"}
    end
  end

  defp int_in(env, key, default, lo, hi) do
    case Map.fetch(env, key) do
      :error -> {:ok, default}
      {:ok, raw} -> parse_in(raw, key, lo, hi)
    end
  end

  # the rejected value is not echoed
  defp parse_in(raw, key, lo, hi) do
    case Integer.parse(raw) do
      {value, ""} when value >= lo and value <= hi -> {:ok, value}
      _other -> {:error, "#{key} must be an integer in [#{lo}, #{hi}]"}
    end
  end
end
