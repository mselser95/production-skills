// The HTTP surface: GET /healthz /readyz /metrics /balance, POST /deposit /withdraw (`?id=...&amount=...`). Every
// request runs in an `http <METHOD> <route>` span parented to the incoming `traceparent`; the continued `traceparent`
// is returned on the response. The router is a function from Request to Response: no sockets here.
// NOTHING but /healthz and /metrics is served before the ledger has recovered: /balance and the commands answer 503
// (the guard is the positive "recovered" state, never "refuse only when recovery failed").
#pragma once

#include <atomic>
#include <string>

#include "orchestration/ledger_service.hpp"
#include "shell/http_parser.hpp"
#include "shell/logs.hpp"
#include "shell/metrics.hpp"
#include "shell/observability.hpp"
#include "shell/trace.hpp"

namespace service::shell {

struct Response {
  int status{200};
  std::string content_type{"text/plain; charset=utf-8"};
  std::string body;
  std::string traceparent;
};

/// Readiness inputs the router does not own: set by the process lifecycle.
struct Lifecycle {
  std::atomic<bool> draining{false};
  std::atomic<bool> recovery_failed{false};
};

class Router {
 public:
  Router(orchestration::LedgerService& ledger, Metrics& metrics, Observability& observability, Logger& logger,
         IdSource& ids, Lifecycle& lifecycle)
      : ledger_(ledger),
        metrics_(metrics),
        observability_(observability),
        logger_(logger),
        ids_(ids),
        lifecycle_(lifecycle) {}

  [[nodiscard]] Response handle(const Request& request);
  /// The surface of the optional probe-only listener: GET /healthz and GET /readyz, everything else 404.
  [[nodiscard]] Response handle_probe_only(const Request& request);

 private:
  [[nodiscard]] Response dispatch(const Request& request);
  [[nodiscard]] Response command(const Request& request, core::Kind kind);

  orchestration::LedgerService& ledger_;
  Metrics& metrics_;
  Observability& observability_;
  Logger& logger_;
  IdSource& ids_;
  Lifecycle& lifecycle_;
};

}  // namespace service::shell
