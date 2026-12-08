#include "shell/router.hpp"

#include <algorithm>
#include <charconv>
#include <utility>

namespace service::shell {
namespace {

Response text(int status, std::string body) {
  Response r;
  r.status = status;
  r.body = std::move(body);
  return r;
}

std::string_view find_param(const std::vector<Param>& params, std::string_view key) {
  const auto it = std::ranges::find(params, key, &Param::key);
  return it == params.end() ? std::string_view{} : std::string_view(it->value);
}

// An unparsable, missing or out-of-range amount becomes -1: the core refuses it as an invalid event.
std::int64_t parse_amount(std::string_view raw) {
  std::int64_t value = 0;
  const auto [ptr, ec] = std::from_chars(raw.data(), raw.data() + raw.size(), value);
  if (raw.empty() || ec != std::errc{} || ptr != raw.data() + raw.size()) {
    return -1;
  }
  return value;
}

constexpr std::array<std::string_view, 6> kRoutes{"/healthz", "/readyz",  "/metrics",
                                                  "/balance", "/deposit", "/withdraw"};

std::string route_name(const std::string& path) {
  return std::ranges::find(kRoutes, path) != kRoutes.end() ? path : std::string("other");
}

int status_of(core::Outcome outcome) {
  switch (outcome) {
    case core::Outcome::Applied:
    case core::Outcome::Duplicate:
      return 200;
    case core::Outcome::Rejected:
      return 409;
    case core::Outcome::Invalid:
      return 400;
  }
  return 500;
}

}  // namespace

Response Router::handle(const Request& request) {
  const Trace trace = trace_from_header(request.traceparent, ids_);
  const ScopedTrace scope(trace);
  Response response = dispatch(request);
  response.traceparent = to_header(trace);
  observability_.record(SpanRecord{"http " + request.method + " " + route_name(request.path), trace.trace_id,
                                   trace.span_id, trace.parent_id});
  return response;
}

Response Router::handle_probe_only(const Request& request) {
  if (request.path != "/healthz" && request.path != "/readyz") {
    return text(404, "not found\n");
  }
  return handle(request);
}

Response Router::dispatch(const Request& request) {
  const std::string& path = request.path;
  const bool get = request.method == "GET";
  const bool post = request.method == "POST";
  if (path == "/healthz") {
    return get ? text(200, "ok\n") : text(405, "method not allowed\n");
  }
  if (path == "/metrics") {
    return get ? text(200, metrics_.scrape()) : text(405, "method not allowed\n");
  }
  if (path == "/readyz") {
    if (!get) {
      return text(405, "method not allowed\n");
    }
    if (lifecycle_.draining.load()) {
      return text(503, "draining\n");
    }
    if (lifecycle_.recovery_failed.load()) {
      return text(503, "recovery failed\n");
    }
    return ledger_.recovered() ? text(200, "ready\n") : text(503, "recovering\n");
  }
  if (path == "/balance") {
    if (!get) {
      return text(405, "method not allowed\n");
    }
    const auto balance = ledger_.balance();
    return balance ? text(200, std::to_string(*balance) + "\n") : text(503, "recovering\n");
  }
  if (path == "/deposit" || path == "/withdraw") {
    if (!post) {
      return text(405, "method not allowed\n");
    }
    return command(request, path == "/deposit" ? core::Kind::Deposit : core::Kind::Withdraw);
  }
  return text(404, "not found\n");
}

Response Router::command(const Request& request, core::Kind kind) {
  std::string id;
  std::int64_t amount = -1;
  if (const auto params = parse_query(request.query)) {
    id = std::string(find_param(*params, "id"));
    amount = parse_amount(find_param(*params, "amount"));
  }
  const auto outcome = ledger_.apply(core::Event{id, kind, amount});
  if (outcome) {
    return text(status_of(*outcome), std::string(core::label(*outcome)) + "\n");
  }
  switch (outcome.error()) {
    case orchestration::ServiceError::NotRecovered:
      return text(503, "recovering\n");
    case orchestration::ServiceError::JournalFailed:
      logger_.error("journal append failed", {{"command", std::string(core::label(kind))}});
      return text(503, "journal unavailable\n");
  }
  return text(500, "internal error\n");
}

}  // namespace service::shell
