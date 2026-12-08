#include "core/event.hpp"

#include <algorithm>

namespace service::core {

std::string_view label(Kind kind) noexcept {
  switch (kind) {
    case Kind::Deposit:
      return "deposit";
    case Kind::Withdraw:
      return "withdraw";
  }
  return "unknown";  // reached only by a value outside the enumeration; never a default branch of the switch above
}

bool valid_id(std::string_view id) noexcept {
  if (id.empty() || id.size() > kMaxIdLength) {
    return false;
  }
  return std::ranges::all_of(id, [](char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' ||
           c == ':' || c == '-';
  });
}

bool valid(const Event& event) noexcept {
  return valid_id(event.id) && event.amount > 0;
}

}  // namespace service::core
