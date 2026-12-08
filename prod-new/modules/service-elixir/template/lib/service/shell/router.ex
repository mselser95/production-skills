defmodule Service.Shell.Router do
  @moduledoc """
  The HTTP surface: `/healthz`, `/readyz`, `/metrics`, `/balance`, `POST /deposit` and `POST /withdraw`
  (`?id=...&amount=...`). Every request runs in a `http <METHOD> <route>` span parented to the incoming `traceparent`;
  the continued `traceparent` is returned on the response. The plug option is the context map built by
  `Service.Shell.Server` (process names, never pids, so a restarted worker is found again).
  """

  @behaviour Plug

  import Plug.Conn

  alias Service.Core.Event
  alias Service.Orchestration.LedgerServer
  alias Service.Shell.{Lifecycle, Logs, Metrics, Observability, Recovery, Trace}

  @max_query 512
  @routes ["/healthz", "/readyz", "/metrics", "/balance", "/deposit", "/withdraw"]

  @impl Plug
  def init(ctx), do: ctx

  @impl Plug
  def call(conn, ctx) do
    trace = Trace.from_header(conn |> get_req_header("traceparent") |> List.first())
    conn = put_resp_header(conn, "traceparent", Trace.to_header(trace))
    meta = %{trace_id: trace.trace_id, span_id: trace.span_id, parent_id: trace.parent_id}

    Observability.traced("http #{conn.method} #{route_name(conn.request_path)}", meta, fn -> serve(conn, ctx, trace) end)
  end

  defp serve(conn, ctx, trace) do
    dispatch(
      conn.method,
      conn.path_info,
      conn,
      Map.put(ctx, :trace, %{trace_id: trace.trace_id, parent_id: trace.span_id})
    )
  rescue
    exception ->
      Logs.error(ctx.logs, "request failed", %{
        "path" => conn.request_path,
        "error" => inspect(exception.__struct__),
        "trace_id" => trace.trace_id
      })

      reply(conn, 500, "internal error\n")
  catch
    # the writer is restarting (:noproc) or did not answer within the call timeout: the request is shed, never queued here
    :exit, reason ->
      Logs.error(ctx.logs, "ledger unavailable", %{
        "path" => conn.request_path,
        "reason" => inspect(elem_reason(reason)),
        "trace_id" => trace.trace_id
      })

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(503, ~s({"error":"unavailable"}))
  end

  defp elem_reason({reason, {GenServer, _call, _args}}), do: reason
  defp elem_reason(reason), do: reason

  defp dispatch("GET", ["healthz"], conn, _ctx), do: reply(conn, 200, "ok\n")

  defp dispatch("GET", ["readyz"], conn, ctx) do
    if Lifecycle.ready?(ctx.lifecycle), do: recovered_or_not(conn, ctx), else: reply(conn, 503, "draining\n")
  end

  defp dispatch("GET", ["metrics"], conn, ctx), do: reply(conn, 200, Metrics.scrape(ctx.metrics) <> ready_series(ctx))

  defp dispatch("GET", ["balance"], conn, ctx),
    do: reply(conn, 200, "#{LedgerServer.balance(ctx.ledger, timeout(ctx))}\n")

  defp dispatch("POST", ["deposit"], conn, ctx), do: write(conn, ctx, :deposit)
  defp dispatch("POST", ["withdraw"], conn, ctx), do: write(conn, ctx, :withdraw)

  defp dispatch(_method, [route], conn, _ctx) when route in ["deposit", "withdraw"],
    do: reply(conn, 405, "method not allowed\n")

  defp dispatch(_method, _path, conn, _ctx), do: reply(conn, 404, "not found\n")

  defp write(conn, ctx, kind) do
    params = query(conn)
    id = if is_binary(params["id"]), do: params["id"], else: ""
    event = %Event{id: id, kind: kind, amount: amount(params["amount"])}

    case LedgerServer.apply_event(ctx.ledger, event, ctx.trace, timeout(ctx)) do
      {:ok, outcome} -> reply(conn, status(outcome), Atom.to_string(outcome) <> "\n")
      {:error, {:journal, _reason}} -> reply(conn, 503, "journal unavailable\n")
    end
  end

  defp timeout(ctx), do: Map.get(ctx, :call_timeout, 5000)

  defp status(:applied), do: 200
  defp status(:duplicate), do: 200
  defp status(:rejected), do: 409
  defp status(:invalid), do: 400

  # a query longer than the bound, or one that does not decode, yields no parameters (so the event is invalid)
  defp query(%Plug.Conn{query_string: raw}) when byte_size(raw) <= @max_query do
    Plug.Conn.Query.decode(raw)
  rescue
    _exception -> %{}
  end

  defp query(_conn), do: %{}

  defp amount(raw) when is_binary(raw) do
    case Integer.parse(raw) do
      {n, ""} -> n
      _other -> -1
    end
  end

  defp amount(_missing), do: -1

  defp route_name(path), do: if(path in @routes, do: path, else: "other")

  defp reply(conn, status, body) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(status, body)
  end

  # svc_ready is 1 exactly when /readyz answers 200: serving (not draining) and the writer has recovered; read at scrape time
  defp ready_series(ctx) do
    ready = Lifecycle.ready?(ctx.lifecycle) and Recovery.recovered?(ctx.recovery)
    "# TYPE svc_ready gauge\nsvc_ready #{if ready, do: 1, else: 0}\n"
  end

  # not ready while the writer has not finished rebuilding from the journal, nor after a recovery that failed
  defp recovered_or_not(conn, ctx) do
    if Recovery.recovered?(ctx.recovery), do: reply(conn, 200, "ready\n"), else: reply(conn, 503, "recovering\n")
  end
end
