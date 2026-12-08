// expect: none
// The honest control: allowed headers only, no state, no imports.
#include <cstdint>
#include <expected>
#include <string>

#include "core/event.hpp"

std::expected<std::int64_t, int> fixture_value(const service::core::Event& e) {
  if (!service::core::valid(e)) {
    return std::unexpected(1);
  }
  return e.amount + 1;
}
