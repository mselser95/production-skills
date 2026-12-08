#include "orchestration/journal.hpp"

#include <charconv>
#include <optional>

namespace service::orchestration {
namespace {

std::optional<std::size_t> parse_seq(std::string_view s) {
  std::size_t value = 0;
  const auto [ptr, ec] = std::from_chars(s.data(), s.data() + s.size(), value);
  if (s.empty() || ec != std::errc{} || ptr != s.data() + s.size() || (s.size() > 1 && s.front() == '0')) {
    return std::nullopt;
  }
  return value;
}

std::optional<std::int64_t> parse_amount(std::string_view s) {
  std::int64_t value = 0;
  const auto [ptr, ec] = std::from_chars(s.data(), s.data() + s.size(), value);
  if (s.empty() || ec != std::errc{} || ptr != s.data() + s.size() || s.front() == '+' ||
      (s.size() > 1 && s.front() == '0')) {
    return std::nullopt;
  }
  return value;
}

std::optional<std::string_view> next_field(std::string_view& rest) {
  const std::size_t sp = rest.find(' ');
  if (sp == std::string_view::npos) {
    return std::nullopt;
  }
  const std::string_view field = rest.substr(0, sp);
  rest.remove_prefix(sp + 1);
  return field;
}

std::unexpected<JournalFault> fault(std::size_t record, const char* reason) {
  return std::unexpected(JournalFault{record, reason});
}

}  // namespace

std::expected<std::vector<core::Event>, JournalFault> decode_journal(std::string_view text) {
  std::vector<core::Event> out;
  std::size_t record = 0;
  while (!text.empty()) {
    const std::size_t nl = text.find('\n');
    if (nl == std::string_view::npos) {
      return fault(record, "the last record has no newline");
    }
    if (nl > kMaxJournalLine) {
      return fault(record, "the record is longer than the line limit");
    }
    std::string_view line = text.substr(0, nl);
    text.remove_prefix(nl + 1);

    const auto seq_text = next_field(line);
    const auto kind_text = next_field(line);
    const auto id_text = next_field(line);
    if (!seq_text || !kind_text || !id_text) {
      return fault(record, "the record does not have four fields");
    }
    const auto seq = parse_seq(*seq_text);
    if (!seq) {
      return fault(record, "the sequence number is not a canonical integer");
    }
    if (*seq < record) {
      return fault(record, "the sequence number repeats an earlier record");
    }
    if (*seq > record) {
      return fault(record, "the sequence number skips a record");
    }
    core::Kind kind{};
    if (*kind_text == "deposit") {
      kind = core::Kind::Deposit;
    } else if (*kind_text == "withdraw") {
      kind = core::Kind::Withdraw;
    } else {
      return fault(record, "the event kind is unknown");
    }
    if (!core::valid_id(*id_text)) {
      return fault(record, "the id is not admissible");
    }
    const auto amount = parse_amount(line);
    if (!amount || *amount <= 0) {
      return fault(record, "the amount is not a positive 64-bit integer");
    }
    out.push_back(core::Event{std::string(*id_text), kind, *amount});
    ++record;
  }
  return out;
}

std::string encode_record(std::size_t seq, const core::Event& event) {
  return std::to_string(seq) + " " + std::string(core::label(event.kind)) + " " + event.id + " " +
         std::to_string(event.amount) + "\n";
}

}  // namespace service::orchestration
