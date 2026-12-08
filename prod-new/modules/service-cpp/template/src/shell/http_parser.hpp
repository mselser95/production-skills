// A strict HTTP/1.1 request-head parser with hard limits. It is a pure function of the bytes read so far: no sockets,
// no clock, no allocation beyond the result. Not supported on purpose (each is refused, never half-handled): chunked or
// any other transfer coding (501), `Expect` (417), obsolete header folding, a request line or head over the limits
// (414/431), a body over the limit (413), a method outside the allowlist (405), any version but HTTP/1.0 and HTTP/1.1.
// Every connection is answered once and closed (`Connection: close`): no keep-alive, no pipelining.
#pragma once

#include <cstddef>
#include <expected>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace service::shell {

inline constexpr std::size_t kMaxRequestLine = 2048;
inline constexpr std::size_t kMaxHeadBytes = 8192;
inline constexpr std::size_t kMaxHeaders = 32;
inline constexpr std::size_t kMaxBodyBytes = 1024;
inline constexpr std::size_t kMaxQuery = 512;

struct Request {
  std::string method;       // GET or POST
  std::string path;         // [A-Za-z0-9/._-]+, starts with '/'
  std::string query;        // without the '?'; at most kMaxQuery bytes
  std::string traceparent;  // empty when absent or sent more than once
  std::size_t content_length{0};
};

struct ParseError {
  int status{400};
  std::string reason;
};

struct NeedMore {};

struct Complete {
  Request request;
  std::size_t head_bytes{0};  // bytes of the head including the blank line; the body (content_length bytes) follows
};

using ParseResult = std::variant<NeedMore, Complete, ParseError>;

[[nodiscard]] ParseResult parse_request(std::string_view buffer);

struct Param {
  std::string key;
  std::string value;
};

/// `a=b&c=d`: at most 8 parameters, no empty key, no percent-decoding, a repeated key is refused.
[[nodiscard]] std::expected<std::vector<Param>, std::string> parse_query(std::string_view query);

}  // namespace service::shell
