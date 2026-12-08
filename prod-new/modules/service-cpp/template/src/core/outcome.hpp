// What deciding one event produced, as the caller and the metrics see it. Domain refusals are values, never exceptions.
#pragma once

#include <cstdint>
#include <string_view>

namespace service::core {

enum class Outcome : std::uint8_t { Applied, Duplicate, Rejected, Invalid };

/// Every way deciding an event can refuse.
enum class DomainError : std::uint8_t { InvalidEvent, UnknownKind, AlreadySeen, InsufficientFunds, BalanceOverflow };

[[nodiscard]] std::string_view label(Outcome outcome) noexcept;
[[nodiscard]] std::string_view label(DomainError error) noexcept;

/// The outcome a refusal is reported as (HTTP 409 for Rejected, 400 for Invalid, 200 for Duplicate).
[[nodiscard]] Outcome outcome_of(DomainError error) noexcept;

}  // namespace service::core
