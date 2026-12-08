#include "orchestration/recovery_error.hpp"

#include <string_view>

namespace service::orchestration {

std::string RecoveryError::message() const {
  switch (kind) {
    case Kind::Refused:
      return "journal entry " + std::to_string(index) + " (id " + id +
             ") was refused on replay: " + std::string(core::label(reason));
    case Kind::NotFresh:
      return "the service is not fresh: recover runs once, before the first command";
    case Kind::JournalMalformed:
      return "journal record " + std::to_string(index) + " is malformed: " + detail;
    case Kind::StoreUnavailable:
      return "the journal could not be read: " + detail;
  }
  return "recovery failed";
}

}  // namespace service::orchestration
