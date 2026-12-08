// The single writer: decides with the pure core, journals BEFORE advancing the state, then reports. A failing journal
// leaves the state untouched and is counted as a failed command. The duplicate check, the journal append and the index
// update happen under one lock. The journal is the source of truth: `recover` rebuilds the balance and the idempotency
// window from it, so a restarted writer over the same journal continues where the crashed one stopped.
// NOTHING is served before a successful recovery: every command and read checks the positive state "recovered", so a
// service that never ran `recover`, or whose `recover` failed, refuses them all.
#pragma once

#include <atomic>
#include <cstdint>
#include <expected>
#include <mutex>
#include <span>
#include <string>
#include <vector>

#include "core/event.hpp"
#include "core/ledger.hpp"
#include "core/outcome.hpp"
#include "orchestration/event_store.hpp"
#include "orchestration/recovery_error.hpp"
#include "orchestration/seen_window.hpp"
#include "orchestration/telemetry.hpp"

namespace service::orchestration {

enum class ServiceError : unsigned char {
  NotRecovered,   // refused: the journal has not been replayed successfully
  JournalFailed,  // the append failed: nothing changed
};

class LedgerService {
 public:
  LedgerService(EventStore& store, Telemetry& telemetry, SeenWindow window);

  /// True once `recover` succeeded. Lock-free, so readiness never waits behind a slow journal append.
  [[nodiscard]] bool recovered() const noexcept { return state_.load(std::memory_order_acquire) == State::Recovered; }

  /// Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. A domain refusal is an
  /// Outcome, not an error.
  [[nodiscard]] std::expected<core::Outcome, ServiceError> apply(const core::Event& event);

  /// Rebuilds the state from the journal, once, before the first command. EVERY entry is applied in order whatever the
  /// window says; an id that occurs twice ends at the position of its LAST occurrence in the window. An entry the core
  /// refuses fails the recovery naming its index and id, and the service keeps refusing everything.
  [[nodiscard]] std::expected<void, RecoveryError> recover(std::span<const core::Event> journal);

  /// Records that the journal could not even be decoded or read: the service is Failed and recovery is spent.
  void fail_recovery();

  [[nodiscard]] std::expected<std::int64_t, ServiceError> balance() const;
  [[nodiscard]] std::vector<std::string> window_members() const;

 private:
  enum class State : unsigned char { Unrecovered, Recovered, Failed };

  EventStore& store_;
  Telemetry& telemetry_;
  mutable std::mutex mutex_;
  std::atomic<State> state_{State::Unrecovered};
  core::Ledger ledger_;
  SeenWindow seen_;
};

}  // namespace service::orchestration
