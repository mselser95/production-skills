#include "core/ledger.hpp"

namespace service::core {

std::expected<Ledger, DomainError> Ledger::decide(const Event& event, bool already_seen) const noexcept {
  switch (event.kind) {
    case Kind::Deposit:
    case Kind::Withdraw:
      break;
    default:
      return std::unexpected(DomainError::UnknownKind);
  }
  if (!valid(event)) {
    return std::unexpected(DomainError::InvalidEvent);
  }
  if (already_seen) {
    return std::unexpected(DomainError::AlreadySeen);
  }
  Ledger next = *this;
  switch (event.kind) {
    case Kind::Deposit:
      if (balance_ > kMaxBalance - event.amount) {
        return std::unexpected(DomainError::BalanceOverflow);
      }
      next.balance_ = balance_ + event.amount;
      return next;
    case Kind::Withdraw:
      if (balance_ < event.amount) {
        return std::unexpected(DomainError::InsufficientFunds);
      }
      next.balance_ = balance_ - event.amount;
      return next;
  }
  return std::unexpected(DomainError::UnknownKind);
}

}  // namespace service::core
