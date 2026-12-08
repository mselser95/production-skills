#include "orchestration/ledger_service.hpp"

#include <utility>

namespace service::orchestration {

LedgerService::LedgerService(EventStore& store, Telemetry& telemetry, SeenWindow window)
    : store_(store), telemetry_(telemetry), ledger_(core::Ledger::empty()), seen_(std::move(window)) {}

std::expected<core::Outcome, ServiceError> LedgerService::apply(const core::Event& event) {
  const std::lock_guard lock(mutex_);
  if (!recovered()) {
    return std::unexpected(ServiceError::NotRecovered);
  }
  const std::string command(core::label(event.kind));
  std::expected<core::Outcome, ServiceError> result = core::Outcome::Invalid;
  telemetry_.in_span("svc." + command, [&] {
    const auto decided = ledger_.decide(event, seen_.contains(event.id));
    if (!decided) {
      const core::Outcome outcome = core::outcome_of(decided.error());
      telemetry_.command(command, core::label(outcome));
      result = outcome;
      return;
    }
    if (!store_.append(event)) {
      telemetry_.command(command, "failed");
      result = std::unexpected(ServiceError::JournalFailed);
      return;
    }
    ledger_ = *decided;
    seen_.add(event.id);
    telemetry_.balance(ledger_.balance());
    telemetry_.command(command, core::label(core::Outcome::Applied));
    result = core::Outcome::Applied;
  });
  return result;
}

std::expected<void, RecoveryError> LedgerService::recover(std::span<const core::Event> journal) {
  const std::lock_guard lock(mutex_);
  if (state_.load(std::memory_order_acquire) != State::Unrecovered) {
    return std::unexpected(RecoveryError::not_fresh());
  }
  SeenWindow candidate = seen_.cleared();
  core::Ledger rebuilt = core::Ledger::empty();
  std::size_t index = 0;
  for (const core::Event& event : journal) {
    const auto next = rebuilt.decide(event, false);
    if (!next) {
      state_.store(State::Failed, std::memory_order_release);
      return std::unexpected(RecoveryError::refused(index, event.id, next.error()));
    }
    rebuilt = *next;
    candidate.replay(event.id);
    ++index;
  }
  ledger_ = rebuilt;
  seen_ = std::move(candidate);
  state_.store(State::Recovered, std::memory_order_release);
  telemetry_.balance(ledger_.balance());
  return {};
}

void LedgerService::fail_recovery() {
  const std::lock_guard lock(mutex_);
  if (state_.load(std::memory_order_acquire) == State::Unrecovered) {
    state_.store(State::Failed, std::memory_order_release);
  }
}

std::expected<std::int64_t, ServiceError> LedgerService::balance() const {
  const std::lock_guard lock(mutex_);
  if (!recovered()) {
    return std::unexpected(ServiceError::NotRecovered);
  }
  return ledger_.balance();
}

std::vector<std::string> LedgerService::window_members() const {
  const std::lock_guard lock(mutex_);
  return seen_.members();
}

}  // namespace service::orchestration
