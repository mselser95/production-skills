// The journal's text format and its strict decoder. One record per line: `<seq> <deposit|withdraw> <id> <amount>`.
// `seq` starts at 0 and rises by one per record: a repeated or skipped sequence number is a fault (a duplicate or a
// lost record), and so is a malformed line, an unknown kind, a bad id, an amount that is not a positive 64-bit
// integer, a missing final newline, or a record longer than the line limit. The same id MAY appear in two records: it
// left the bounded window between its two applications.
#pragma once

#include <cstddef>
#include <expected>
#include <string>
#include <string_view>
#include <vector>

#include "core/event.hpp"

namespace service::orchestration {

inline constexpr std::size_t kMaxJournalLine = 128;

struct JournalFault {
  std::size_t record{0};  // zero-based index of the faulty record
  std::string reason;     // a fixed phrase: never the offending text, never an amount
};

[[nodiscard]] std::expected<std::vector<core::Event>, JournalFault> decode_journal(std::string_view text);

/// The inverse of the decoder for one record (what a durable store would write).
[[nodiscard]] std::string encode_record(std::size_t seq, const core::Event& event);

}  // namespace service::orchestration
