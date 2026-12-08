// Units ledger: an immutable value holding only the balance. Deciding an event never mutates anything and never
// performs IO, so the rules (conservation, no overdraft, idempotency) are testable without a service around them.
// The set of ids already seen is NOT held here: the caller owns that index, bounded, and passes the answer in.
// The balance is capped at the signed 64-bit maximum, the range of the wire format: a deposit past it is rejected.
#pragma once

#include <cstdint>
#include <expected>
#include <limits>

#include "core/event.hpp"
#include "core/outcome.hpp"

namespace service::core {

class Ledger {
 public:
  static constexpr std::int64_t kMaxBalance = std::numeric_limits<std::int64_t>::max();

  [[nodiscard]] static Ledger empty() noexcept { return Ledger{}; }

  [[nodiscard]] std::int64_t balance() const noexcept { return balance_; }

  /// The ledger after `event`, or why the event was refused. Exhaustive over `Kind`: an unknown kind is refused, never
  /// treated as a withdrawal.
  [[nodiscard]] std::expected<Ledger, DomainError> decide(const Event& event, bool already_seen) const noexcept;

  friend bool operator==(const Ledger&, const Ledger&) = default;

 private:
  std::int64_t balance_{0};
};

}  // namespace service::core
