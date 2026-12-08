// The Telemetry adapter: counts commands, publishes the balance gauge and records spans. A span is a child of the
// request's span (`ScopedTrace` sets the current trace of the calling thread). Spans are kept in a bounded ring and
// logged by nobody: no exporter is wired, so no trace leaves the process (README, "Not provided").
#pragma once

#include <cstddef>
#include <deque>
#include <mutex>
#include <string>
#include <vector>

#include "orchestration/telemetry.hpp"
#include "shell/metrics.hpp"
#include "shell/trace.hpp"

namespace service::shell {

struct SpanRecord {
  std::string name;
  std::string trace_id;
  std::string span_id;
  std::string parent_id;
};

/// Makes `trace` the current span of this thread for the lifetime of the object.
class ScopedTrace {
 public:
  explicit ScopedTrace(const Trace& trace) noexcept;
  ScopedTrace(const ScopedTrace&) = delete;
  ScopedTrace& operator=(const ScopedTrace&) = delete;
  ScopedTrace(ScopedTrace&&) = delete;
  ScopedTrace& operator=(ScopedTrace&&) = delete;
  ~ScopedTrace();

 private:
  const Trace* previous_;
};

class Observability final : public orchestration::Telemetry {
 public:
  static constexpr std::size_t kSpanRing = 1024;

  Observability(Metrics& metrics, IdSource& ids) : metrics_(metrics), ids_(ids) {}

  void in_span(std::string_view name, const std::function<void()>& body) override;
  void command(std::string_view command, std::string_view outcome) override { metrics_.command(command, outcome); }
  void balance(std::int64_t minor_units) override { metrics_.balance(minor_units); }

  /// Records a span that was run by the caller (the HTTP span).
  void record(SpanRecord span);
  [[nodiscard]] std::vector<SpanRecord> spans() const;

 private:
  Metrics& metrics_;
  IdSource& ids_;
  mutable std::mutex mutex_;
  std::deque<SpanRecord> ring_;
};

}  // namespace service::shell
