// Why a recovery did not happen. The message names the journal entry's index and id, never an amount.
#pragma once

#include <cstddef>
#include <string>
#include <utility>

#include "core/outcome.hpp"

namespace service::orchestration {

struct RecoveryError {
  enum class Kind : unsigned char {
    Refused,           // the core refused the entry at `index` on replay
    NotFresh,          // recover already ran, failed, or a command was applied
    JournalMalformed,  // the journal text did not decode (a bad, duplicate or out-of-order record at `index`)
    StoreUnavailable,  // the journal could not be read
  };

  Kind kind{Kind::NotFresh};
  std::size_t index{0};
  std::string id;
  core::DomainError reason{core::DomainError::InvalidEvent};
  std::string detail;

  [[nodiscard]] static RecoveryError refused(std::size_t index, std::string id, core::DomainError reason) {
    return RecoveryError{Kind::Refused, index, std::move(id), reason, ""};
  }
  [[nodiscard]] static RecoveryError not_fresh() {
    return RecoveryError{Kind::NotFresh, 0, "", core::DomainError::InvalidEvent, ""};
  }
  [[nodiscard]] static RecoveryError malformed(std::size_t index, std::string detail) {
    return RecoveryError{Kind::JournalMalformed, index, "", core::DomainError::InvalidEvent, std::move(detail)};
  }
  [[nodiscard]] static RecoveryError unavailable(std::string detail) {
    return RecoveryError{Kind::StoreUnavailable, 0, "", core::DomainError::InvalidEvent, std::move(detail)};
  }

  [[nodiscard]] std::string message() const;
};

}  // namespace service::orchestration
