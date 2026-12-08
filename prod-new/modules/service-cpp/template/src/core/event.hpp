// The ledger's command and its admissibility rule. Pure: no IO, no clock, no randomness, no global state.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>

namespace service::core {

/// The two commands the ledger knows. A value outside this list (a bad cast, a decoder bug) is refused by
/// `Ledger::decide`.
enum class Kind : std::uint8_t { Deposit, Withdraw };

/// The lowercase name used in metrics, spans, logs and the journal format. Total over `Kind`, no default branch.
[[nodiscard]] std::string_view label(Kind kind) noexcept;

inline constexpr std::size_t kMaxIdLength = 64;

/// One ledger command with a caller-chosen id: the id makes a re-delivery harmless.
struct Event {
  std::string id;
  Kind kind{Kind::Deposit};
  std::int64_t amount{0};

  friend bool operator==(const Event&, const Event&) = default;
};

/// An id is 1..64 characters of [A-Za-z0-9._:-]: safe in a journal line, a log line and a query string.
[[nodiscard]] bool valid_id(std::string_view id) noexcept;

/// Admissible: a valid id and a positive amount.
[[nodiscard]] bool valid(const Event& event) noexcept;

}  // namespace service::core
