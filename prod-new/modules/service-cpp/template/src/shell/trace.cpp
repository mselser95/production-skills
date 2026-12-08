#include "shell/trace.hpp"

#include <algorithm>

namespace service::shell {
namespace {

bool lower_hex(std::string_view s) {
  return std::ranges::all_of(s, [](char c) { return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'); });
}

bool all_zero(std::string_view s) {
  return std::ranges::all_of(s, [](char c) { return c == '0'; });
}

Trace fresh(IdSource& ids) {
  return Trace{ids.hex(16), ids.hex(8), "", "01"};
}

}  // namespace

namespace {
std::uint64_t device_seed() {
  std::random_device device;
  return (static_cast<std::uint64_t>(device()) << 32U) | device();
}
}  // namespace

RandomIds::RandomIds() : gen_(device_seed()) {}

std::string RandomIds::hex(std::size_t bytes) {
  static constexpr std::string_view kDigits = "0123456789abcdef";
  const std::lock_guard lock(mutex_);
  for (;;) {
    std::string out;
    for (std::size_t i = 0; i < bytes; ++i) {
      const auto b = static_cast<unsigned>(gen_() & 0xFFU);
      out.push_back(kDigits[b >> 4U]);
      out.push_back(kDigits[b & 0xFU]);
    }
    if (!all_zero(out)) {
      return out;
    }
  }
}

Trace trace_from_header(std::string_view header, IdSource& ids) {
  // 00-<32 hex>-<16 hex>-<2 hex>
  if (header.size() != 55 || !header.starts_with("00-") || header[35] != '-' || header[52] != '-') {
    return fresh(ids);
  }
  const std::string_view trace_id = header.substr(3, 32);
  const std::string_view parent = header.substr(36, 16);
  const std::string_view flags = header.substr(53, 2);
  if (!lower_hex(trace_id) || !lower_hex(parent) || !lower_hex(flags) || all_zero(trace_id) || all_zero(parent)) {
    return fresh(ids);
  }
  return Trace{std::string(trace_id), ids.hex(8), std::string(parent), std::string(flags)};
}

std::string to_header(const Trace& trace) {
  return "00-" + trace.trace_id + "-" + trace.span_id + "-" + trace.flags;
}

}  // namespace service::shell
