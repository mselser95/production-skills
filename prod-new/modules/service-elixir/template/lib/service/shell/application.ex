defmodule Service.Shell.Application do
  @moduledoc """
  Starts the service from the process environment. `prep_stop/1` runs on SIGTERM (a release stops the VM with
  `init:stop`): readiness flips to 503 first, the drain period passes, and only then does OTP stop the tree, listener
  first, which lets the requests in flight finish.
  """

  use Application

  alias Service.Shell.{Config, Logs, Server}

  @impl true
  def start(_type, _args) do
    case Config.from_environment() do
      {:ok, config} ->
        {:ok, supervisor} = Server.start_link(config)
        Logs.info("started", %{"revision" => config.revision, "port" => Integer.to_string(Server.port(supervisor))})
        {:ok, supervisor, %{config: config, supervisor: supervisor}}

      {:error, message} ->
        Logs.error("invalid configuration", %{"error" => message})
        {:error, message}
    end
  end

  @impl true
  def prep_stop(%{config: config, supervisor: supervisor} = state) do
    Logs.info("draining", %{})
    Server.drain(config, supervisor)
    state
  end
end
