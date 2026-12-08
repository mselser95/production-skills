// libFuzzer target: the HTTP request parser, the query parser and the trace-context parser on arbitrary bytes. The
// invariants below must hold for every input; a crash, a sanitizer report or a failed invariant is a finding.
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <string_view>
#include <variant>

#include "shell/http_parser.hpp"
#include "shell/trace.hpp"

namespace {
struct ZeroIds final : service::shell::IdSource {
  std::string hex(std::size_t bytes) override { return std::string(bytes * 2, 'a'); }
};
}  // namespace

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
  using namespace service::shell;
  const std::string_view input(reinterpret_cast<const char*>(data), size);
  const ParseResult result = parse_request(input);
  if (const auto* done = std::get_if<Complete>(&result)) {
    const Request& r = done->request;
    if (done->head_bytes > input.size() || done->head_bytes > kMaxHeadBytes || r.content_length > kMaxBodyBytes ||
        r.path.empty() || r.path.front() != '/' || r.query.size() > kMaxQuery ||
        (r.method != "GET" && r.method != "POST")) {
      std::abort();
    }
    (void)parse_query(r.query);
    ZeroIds ids;
    const Trace t = trace_from_header(r.traceparent, ids);
    if (t.trace_id.size() != 32 || t.span_id.size() != 16) {
      std::abort();
    }
  }
  return 0;
}
