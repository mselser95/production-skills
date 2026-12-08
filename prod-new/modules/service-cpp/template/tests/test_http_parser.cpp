#include <random>

#include "harness.hpp"
#include "shell/http_parser.hpp"

using namespace service::shell;
using namespace std::string_literals;

namespace {

const Complete* complete(const ParseResult& r) {
  return std::get_if<Complete>(&r);
}
int status(const ParseResult& r) {
  const auto* e = std::get_if<ParseError>(&r);
  return e == nullptr ? 0 : e->status;
}

}  // namespace

TEST(a_plain_request_parses) {
  const auto r = parse_request("POST /deposit?id=a&amount=5 HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc");
  const auto* c = complete(r);
  CHECK(c != nullptr);
  if (c != nullptr) {
    CHECK_EQ(c->request.method, std::string("POST"));
    CHECK_EQ(c->request.path, std::string("/deposit"));
    CHECK_EQ(c->request.query, std::string("id=a&amount=5"));
    CHECK_EQ(c->request.content_length, std::size_t{3});
  }
}

TEST(a_partial_head_asks_for_more) {
  CHECK(std::holds_alternative<NeedMore>(parse_request("GET /healthz HTT")));
  CHECK(std::holds_alternative<NeedMore>(parse_request("GET /healthz HTTP/1.1\r\nHost: x\r\n")));
  CHECK(std::holds_alternative<NeedMore>(parse_request("")));
}

TEST(methods_outside_the_allowlist_are_405) {
  for (const char* m : {"PUT", "DELETE", "HEAD", "OPTIONS", "TRACE", "CONNECT", "PATCH"}) {
    CHECK_EQ(status(parse_request(std::string(m) + " / HTTP/1.1\r\n\r\n")), 405);
  }
  CHECK_EQ(status(parse_request("G@T / HTTP/1.1\r\n\r\n")), 400);
}

TEST(only_http_1_0_and_1_1_are_served) {
  CHECK(complete(parse_request("GET / HTTP/1.0\r\n\r\n")) != nullptr);
  CHECK_EQ(status(parse_request("GET / HTTP/2.0\r\n\r\n")), 505);
  CHECK_EQ(status(parse_request("GET / http/1.1\r\n\r\n")), 505);
}

TEST(chunked_and_every_other_transfer_coding_is_refused) {
  CHECK_EQ(status(parse_request("POST /deposit HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")), 501);
  CHECK_EQ(status(parse_request("POST /deposit HTTP/1.1\r\ntransfer-encoding: identity\r\n\r\n")), 501);
  CHECK_EQ(status(parse_request("POST /deposit HTTP/1.1\r\nExpect: 100-continue\r\n\r\n")), 417);
}

TEST(the_limits_are_enforced) {
  CHECK_EQ(status(parse_request("GET /" + std::string(kMaxRequestLine, 'a') + " HTTP/1.1\r\n\r\n")), 414);
  CHECK_EQ(status(parse_request("GET /" + std::string(kMaxRequestLine, 'a'))), 414);
  CHECK_EQ(status(parse_request("GET /x?" + std::string(kMaxQuery + 1, 'a') + " HTTP/1.1\r\n\r\n")), 414);
  std::string many = "GET / HTTP/1.1\r\n";
  for (std::size_t i = 0; i <= kMaxHeaders; ++i) {
    many += "H" + std::to_string(i) + ": v\r\n";
  }
  CHECK_EQ(status(parse_request(many + "\r\n")), 431);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nX: " + std::string(kMaxHeadBytes, 'a') + "\r\n\r\n")), 431);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nX: " + std::string(kMaxHeadBytes, 'a'))), 431);
  CHECK_EQ(status(parse_request("POST / HTTP/1.1\r\nContent-Length: 1025\r\n\r\n")), 413);
  CHECK(complete(parse_request("POST / HTTP/1.1\r\nContent-Length: 1024\r\n\r\n")) != nullptr);
}

TEST(content_length_is_digits_without_overflow_and_not_conflicting) {
  for (const char* v : {"-1", "+1", "1 2", "0x10", "", "abc", "1.5"}) {
    CHECK_MSG(status(parse_request(std::string("POST / HTTP/1.1\r\nContent-Length: ") + v + "\r\n\r\n")) == 400, v);
  }
  CHECK_EQ(status(parse_request("POST / HTTP/1.1\r\nContent-Length: 99999999999999999999999\r\n\r\n")), 413);
  CHECK_EQ(status(parse_request("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n")), 400);
  CHECK(complete(parse_request("POST / HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n")) != nullptr);
}

TEST(malformed_targets_headers_and_folding_are_400) {
  CHECK_EQ(status(parse_request("GET healthz HTTP/1.1\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET /a b HTTP/1.1\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET /a%2e HTTP/1.1\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET /a#frag HTTP/1.1\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET /../etc HTTP/1.1\r\n\r\n")) == 0,
           true);  // dots are path characters; the router 404s
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nbad header: v\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nX: a\r\n b\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\n: v\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nnocolon\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nX: a\0b\r\n\r\n"s)), 400);
  CHECK_EQ(status(parse_request("GET / HTTP/1.1\r\nX: a\nb\r\n\r\n")), 400);
  CHECK_EQ(status(parse_request("GET  / HTTP/1.1\r\n\r\n")), 400);
}

TEST(a_traceparent_sent_twice_is_dropped) {
  const auto one =
      parse_request("GET / HTTP/1.1\r\nTraceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01\r\n\r\n");
  const auto two = parse_request("GET / HTTP/1.1\r\ntraceparent: a\r\ntraceparent: b\r\n\r\n");
  const auto* first = complete(one);
  const auto* second = complete(two);
  CHECK(first != nullptr && second != nullptr);
  if (first != nullptr && second != nullptr) {
    CHECK(!first->request.traceparent.empty());
    CHECK(second->request.traceparent.empty());
  }
}

TEST(a_query_has_a_closed_shape) {
  CHECK_EQ(parse_query("id=a&amount=5")->size(), std::size_t{2});
  CHECK(parse_query("")->empty());
  CHECK(!parse_query("=x").has_value());
  CHECK(!parse_query("a=1&a=2").has_value());
  CHECK(!parse_query("a=1&b=2&c=3&d=4&e=5&f=6&g=7&h=8&i=9").has_value());
  CHECK(parse_query("flag")->front().value.empty());
}

TEST(random_bytes_never_crash_the_parser_and_a_prefix_never_completes_early) {
  std::mt19937_64 rng(testing::seed());
  const std::string valid = "POST /deposit?id=a&amount=5 HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\nab";
  for (int i = 0; i < 3000; ++i) {
    std::string s;
    const auto n = rng() % 120;
    for (std::size_t k = 0; k < n; ++k) {
      s.push_back(static_cast<char>(rng() % 256));
    }
    (void)parse_request(s);
    // every strict prefix of a valid head, up to the blank line, asks for more
    const std::size_t cut = rng() % (valid.find("\r\n\r\n") + 3);
    CHECK_MSG(std::holds_alternative<NeedMore>(parse_request(std::string_view(valid).substr(0, cut))),
              "seed " + std::to_string(testing::seed()));
  }
}
