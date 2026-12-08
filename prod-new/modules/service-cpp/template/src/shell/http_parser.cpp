#include "shell/http_parser.hpp"

#include <algorithm>
#include <charconv>
#include <cstdint>

namespace service::shell {
namespace {

constexpr std::size_t kMaxParams = 8;

ParseError err(int status, const char* reason) {
  return ParseError{status, reason};
}

bool token_char(char c) {
  if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
    return true;
  }
  constexpr std::string_view kExtra = "!#$%&'*+-.^_`|~";
  return kExtra.find(c) != std::string_view::npos;
}

bool path_char(char c) {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '/' || c == '.' ||
         c == '_' || c == '-';
}

bool visible(char c) {
  return c >= 0x21 && c <= 0x7e;
}

bool iequals(std::string_view a, std::string_view lower) {
  return a.size() == lower.size() && std::ranges::equal(a, lower, [](char x, char y) {
           const char lx = (x >= 'A' && x <= 'Z') ? static_cast<char>(x - 'A' + 'a') : x;
           return lx == y;
         });
}

std::string_view trim(std::string_view s) {
  while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) {
    s.remove_prefix(1);
  }
  while (!s.empty() && (s.back() == ' ' || s.back() == '\t')) {
    s.remove_suffix(1);
  }
  return s;
}

std::expected<Request, ParseError> parse_request_line(std::string_view line) {
  if (line.size() > kMaxRequestLine) {
    return std::unexpected(err(414, "request line too long"));
  }
  const std::size_t s1 = line.find(' ');
  const std::size_t s2 = s1 == std::string_view::npos ? s1 : line.find(' ', s1 + 1);
  if (s1 == std::string_view::npos || s2 == std::string_view::npos ||
      line.find(' ', s2 + 1) != std::string_view::npos) {
    return std::unexpected(err(400, "malformed request line"));
  }
  const std::string_view method = line.substr(0, s1);
  const std::string_view target = line.substr(s1 + 1, s2 - s1 - 1);
  const std::string_view version = line.substr(s2 + 1);
  if (!std::ranges::all_of(method, token_char) || method.empty()) {
    return std::unexpected(err(400, "malformed method"));
  }
  if (method != "GET" && method != "POST") {
    return std::unexpected(err(405, "method not allowed"));
  }
  if (version != "HTTP/1.1" && version != "HTTP/1.0") {
    return std::unexpected(err(505, "http version not supported"));
  }
  if (target.empty() || target.front() != '/' || !std::ranges::all_of(target, visible) ||
      target.find('#') != std::string_view::npos) {
    return std::unexpected(err(400, "malformed request target"));
  }
  const std::size_t q = target.find('?');
  const std::string_view path = target.substr(0, q);
  const std::string_view query = q == std::string_view::npos ? std::string_view{} : target.substr(q + 1);
  if (!std::ranges::all_of(path, path_char)) {
    return std::unexpected(err(400, "malformed request path"));
  }
  if (query.size() > kMaxQuery) {
    return std::unexpected(err(414, "query too long"));
  }
  Request req;
  req.method = std::string(method);
  req.path = std::string(path);
  req.query = std::string(query);
  return req;
}

}  // namespace

ParseResult parse_request(std::string_view buffer) {
  const std::size_t first_eol = buffer.find("\r\n");
  if (first_eol == std::string_view::npos) {
    return buffer.size() > kMaxRequestLine ? ParseResult{err(414, "request line too long")} : ParseResult{NeedMore{}};
  }
  const std::size_t end = buffer.find("\r\n\r\n");
  if (end == std::string_view::npos) {
    return buffer.size() >= kMaxHeadBytes ? ParseResult{err(431, "request head too large")} : ParseResult{NeedMore{}};
  }
  const std::size_t head_bytes = end + 4;
  if (head_bytes > kMaxHeadBytes) {
    return err(431, "request head too large");
  }
  auto request = parse_request_line(buffer.substr(0, first_eol));
  if (!request) {
    return request.error();
  }
  std::string_view rest = buffer.substr(first_eol + 2, end - first_eol - 2 + 2);  // headers, each ending in CRLF
  std::size_t headers = 0;
  bool have_length = false;
  std::size_t traceparents = 0;
  while (!rest.empty()) {
    const std::size_t eol = rest.find("\r\n");
    if (eol == std::string_view::npos) {
      break;
    }
    const std::string_view line = rest.substr(0, eol);
    rest.remove_prefix(eol + 2);
    if (++headers > kMaxHeaders) {
      return err(431, "too many headers");
    }
    if (line.empty() || line.front() == ' ' || line.front() == '\t') {
      return err(400, "obsolete header folding is not supported");
    }
    const std::size_t colon = line.find(':');
    if (colon == std::string_view::npos || colon == 0) {
      return err(400, "malformed header");
    }
    const std::string_view name = line.substr(0, colon);
    const std::string_view value = trim(line.substr(colon + 1));
    if (!std::ranges::all_of(name, token_char)) {
      return err(400, "malformed header name");
    }
    if (!std::ranges::all_of(value, [](char c) { return c == '\t' || (c >= 0x20 && c <= 0x7e); })) {
      return err(400, "malformed header value");
    }
    if (iequals(name, "transfer-encoding")) {
      return err(501, "transfer codings are not supported");
    }
    if (iequals(name, "expect")) {
      return err(417, "expectations are not supported");
    }
    if (iequals(name, "content-length")) {
      std::uint64_t length = 0;
      const auto [ptr, ec] = std::from_chars(value.data(), value.data() + value.size(), length);
      if (value.empty() || ec == std::errc::invalid_argument || ptr != value.data() + value.size()) {
        return err(400, "malformed content-length");
      }
      if (ec == std::errc::result_out_of_range || length > kMaxBodyBytes) {
        return err(413, "body too large");
      }
      if (have_length && request->content_length != length) {
        return err(400, "conflicting content-length");
      }
      have_length = true;
      request->content_length = static_cast<std::size_t>(length);
    } else if (iequals(name, "traceparent")) {
      ++traceparents;
      request->traceparent = std::string(value);
    }
  }
  if (traceparents != 1) {
    request->traceparent.clear();  // sent twice: ambiguous, so a new trace starts
  }
  return Complete{*std::move(request), head_bytes};
}

std::expected<std::vector<Param>, std::string> parse_query(std::string_view query) {
  std::vector<Param> out;
  if (query.size() > kMaxQuery) {
    return std::unexpected(std::string("query too long"));
  }
  while (!query.empty()) {
    const std::size_t amp = query.find('&');
    const std::string_view pair = query.substr(0, amp);
    query = amp == std::string_view::npos ? std::string_view{} : query.substr(amp + 1);
    const std::size_t eq = pair.find('=');
    const std::string_view key = pair.substr(0, eq);
    if (key.empty()) {
      return std::unexpected(std::string("empty parameter name"));
    }
    if (out.size() >= kMaxParams) {
      return std::unexpected(std::string("too many parameters"));
    }
    if (std::ranges::any_of(out, [&](const Param& p) { return p.key == key; })) {
      return std::unexpected(std::string("repeated parameter"));
    }
    out.push_back(
        Param{std::string(key), eq == std::string_view::npos ? std::string() : std::string(pair.substr(eq + 1))});
  }
  return out;
}

}  // namespace service::shell
