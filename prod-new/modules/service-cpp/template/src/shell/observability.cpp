#include "shell/observability.hpp"

namespace service::shell {
namespace {

// The trace of the request this thread is serving: per-thread state in the shell, never visible to the core.
thread_local const Trace* g_current = nullptr;  // NOLINT(cppcoreguidelines-avoid-non-const-global-variables)

}  // namespace

ScopedTrace::ScopedTrace(const Trace& trace) noexcept : previous_(g_current) {
  g_current = &trace;
}
ScopedTrace::~ScopedTrace() {
  g_current = previous_;
}

void Observability::in_span(std::string_view name, const std::function<void()>& body) {
  SpanRecord span{std::string(name), "", ids_.hex(8), ""};
  const Trace* parent = g_current;
  if (parent != nullptr) {
    span.trace_id = parent->trace_id;
    span.parent_id = parent->span_id;
  } else {
    span.trace_id = ids_.hex(16);
  }
  body();
  record(std::move(span));
}

void Observability::record(SpanRecord span) {
  const std::lock_guard lock(mutex_);
  ring_.push_back(std::move(span));
  if (ring_.size() > kSpanRing) {
    ring_.pop_front();
  }
}

std::vector<SpanRecord> Observability::spans() const {
  const std::lock_guard lock(mutex_);
  return {ring_.begin(), ring_.end()};
}

}  // namespace service::shell
