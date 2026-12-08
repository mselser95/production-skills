#include "core/outcome.hpp"

namespace service::core {

std::string_view label(Outcome outcome) noexcept {
  switch (outcome) {
    case Outcome::Applied:
      return "applied";
    case Outcome::Duplicate:
      return "duplicate";
    case Outcome::Rejected:
      return "rejected";
    case Outcome::Invalid:
      return "invalid";
  }
  return "unknown";
}

std::string_view label(DomainError error) noexcept {
  switch (error) {
    case DomainError::InvalidEvent:
      return "invalid_event";
    case DomainError::UnknownKind:
      return "unknown_kind";
    case DomainError::AlreadySeen:
      return "already_seen";
    case DomainError::InsufficientFunds:
      return "insufficient_funds";
    case DomainError::BalanceOverflow:
      return "balance_overflow";
  }
  return "unknown";
}

Outcome outcome_of(DomainError error) noexcept {
  switch (error) {
    case DomainError::InvalidEvent:
    case DomainError::UnknownKind:
      return Outcome::Invalid;
    case DomainError::AlreadySeen:
      return Outcome::Duplicate;
    case DomainError::InsufficientFunds:
    case DomainError::BalanceOverflow:
      return Outcome::Rejected;
  }
  return Outcome::Invalid;
}

}  // namespace service::core
