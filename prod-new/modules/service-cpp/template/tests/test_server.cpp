// The server over real loopback sockets: the composed surface, the limits on the wire, timeouts, concurrency (this
// file is what the ThreadSanitizer run exists for) and the graceful stop.
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <array>
#include <atomic>
#include <thread>

#include "harness.hpp"
#include "shell/server.hpp"
#include "test_support.hpp"

using namespace service;
using namespace std::chrono_literals;

namespace {

struct FixedIds final : shell::IdSource {
  std::string hex(std::size_t bytes) override { return std::string(bytes * 2, 'a'); }
};

int connect_to(std::uint16_t port) {
  const int fd = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(port);
  inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
  if (connect(fd, reinterpret_cast<const sockaddr*>(&addr), sizeof addr) != 0) {
    close(fd);
    return -1;
  }
  return fd;
}

// Sends `request`, reads until the server closes; returns everything received ("" when it closed without answering).
std::string roundtrip(std::uint16_t port, const std::string& request) {
  const int fd = connect_to(port);
  if (fd < 0) {
    return "connect failed";
  }
  std::size_t sent = 0;
  while (sent < request.size()) {
    const ssize_t n = send(fd, request.data() + sent, request.size() - sent, MSG_NOSIGNAL);
    if (n <= 0) {
      break;
    }
    sent += static_cast<std::size_t>(n);
  }
  std::string out;
  std::array<char, 1024> buf{};
  for (;;) {
    const ssize_t n = recv(fd, buf.data(), buf.size(), 0);
    if (n <= 0) {
      break;
    }
    out.append(buf.data(), static_cast<std::size_t>(n));
  }
  close(fd);
  return out;
}

std::string get(std::uint16_t port, const std::string& path) {
  return roundtrip(port, "GET " + path + " HTTP/1.1\r\nHost: x\r\n\r\n");
}
std::string post(std::uint16_t port, const std::string& target) {
  return roundtrip(port, "POST " + target + " HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n");
}

struct App {
  shell::Logger logger{nullptr};
  shell::MemoryStore store;
  FixedIds ids;
  shell::Metrics metrics{"t"};
  shell::Observability observability{metrics, ids};
  orchestration::LedgerService ledger{store, observability, support::window(100000)};
  shell::Lifecycle lifecycle;
  shell::Router router{ledger, metrics, observability, logger, ids, lifecycle};
  std::unique_ptr<shell::Server> server;

  explicit App(std::chrono::milliseconds io = 1000ms) {
    shell::ServerOptions opt;
    opt.io_timeout = io;
    opt.workers = 4;
    auto s = shell::Server::start(opt, [this](const shell::Request& r) { return router.handle(r); });
    CHECK(s.has_value());
    server = std::move(*s);
  }
  [[nodiscard]] std::uint16_t port() const { return server->port(); }
};

bool has(const std::string& haystack, const std::string& needle) {
  return haystack.find(needle) != std::string::npos;
}

}  // namespace

TEST(the_listener_answers_503_before_recovery_and_serves_after) {
  App app;
  CHECK(has(get(app.port(), "/healthz"), "200 OK"));
  CHECK(has(get(app.port(), "/readyz"), "503"));
  CHECK(has(get(app.port(), "/balance"), "503"));
  CHECK(has(post(app.port(), "/deposit?id=a&amount=5"), "503"));
  CHECK(app.store.events()->empty());
  CHECK(app.ledger.recover({}).has_value());
  CHECK(has(get(app.port(), "/readyz"), "200 OK"));
  CHECK(has(post(app.port(), "/deposit?id=a&amount=5"), "applied"));
  CHECK(has(post(app.port(), "/deposit?id=a&amount=5"), "duplicate"));
  CHECK(has(get(app.port(), "/balance"), "\r\n\r\n5\n"));
  CHECK(has(get(app.port(), "/metrics"), "svc_commands_total{command=\"deposit\",outcome=\"applied\"} 1"));
}

TEST(the_response_carries_the_continued_traceparent) {
  App app;
  const std::string tp = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";
  const auto r = roundtrip(app.port(), "GET /healthz HTTP/1.1\r\ntraceparent: " + tp + "\r\n\r\n");
  CHECK(has(r, "traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-aaaaaaaaaaaaaaaa-01\r\n"));
}

TEST(bad_requests_are_refused_with_their_status_on_the_wire) {
  App app;
  CHECK(has(roundtrip(app.port(), "PUT /deposit HTTP/1.1\r\n\r\n"), "405"));
  CHECK(has(roundtrip(app.port(), "POST /deposit HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"), "501"));
  CHECK(has(roundtrip(app.port(), "POST /deposit HTTP/1.1\r\nContent-Length: 4096\r\n\r\n"), "413"));
  CHECK(has(roundtrip(app.port(), "GET /" + std::string(5000, 'a') + " HTTP/1.1\r\n\r\n"), "414"));
  CHECK(has(roundtrip(app.port(), "GET / HTTP/1.1\r\nX: " + std::string(9000, 'a') + "\r\n\r\n"), "431"));
  CHECK(has(roundtrip(app.port(), "garbage\r\n\r\n"), "400"));
}

TEST(a_silent_client_is_closed_at_the_read_deadline_without_blocking_others) {
  App app(300ms);
  const int idle = connect_to(app.port());
  CHECK(idle >= 0);
  const auto start = std::chrono::steady_clock::now();
  CHECK(has(get(app.port(), "/healthz"), "200 OK"));  // served while the idle connection is open
  std::array<char, 16> buf{};
  const ssize_t n = recv(idle, buf.data(), buf.size(), 0);  // the server closes it at its deadline
  CHECK_EQ(n, ssize_t{0});
  CHECK(std::chrono::steady_clock::now() - start < 3s);
  close(idle);
}

TEST(a_body_shorter_than_declared_times_out_and_applies_nothing) {
  App app(300ms);
  CHECK(app.ledger.recover({}).has_value());
  const auto r = roundtrip(app.port(), "POST /deposit?id=a&amount=1 HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc");
  CHECK(r.empty());  // the body never completed: closed at the deadline, nothing applied
  CHECK_EQ(*app.ledger.balance(), 0);
}

TEST(concurrent_clients_see_a_consistent_ledger) {
  App app;
  CHECK(app.ledger.recover({}).has_value());
  constexpr int kThreads = 8;
  constexpr int kEach = 25;
  std::vector<std::thread> threads;
  std::atomic<int> applied{0};
  for (int t = 0; t < kThreads; ++t) {
    threads.emplace_back([&, t] {
      for (int i = 0; i < kEach; ++i) {
        const std::string id = "t" + std::to_string(t) + "-" + std::to_string(i);
        if (has(post(app.port(), "/deposit?id=" + id + "&amount=2"), "applied\n")) {
          ++applied;
        }
        (void)get(app.port(), "/balance");
        (void)get(app.port(), "/metrics");
      }
    });
  }
  for (auto& th : threads) {
    th.join();
  }
  CHECK_EQ(applied.load(), kThreads * kEach);
  CHECK_EQ(*app.ledger.balance(), 2 * kThreads * kEach);
  CHECK_EQ(app.store.events()->size(), static_cast<std::size_t>(kThreads * kEach));
}

TEST(stop_lets_an_in_flight_request_finish_then_refuses_new_connections) {
  auto app = std::make_unique<App>(2000ms);
  const std::uint16_t port = app->port();
  CHECK(app->ledger.recover({}).has_value());
  const int slow = connect_to(port);
  CHECK(slow >= 0);
  const std::string head = "GET /healthz HTTP/1.1\r\n";
  send(slow, head.data(), head.size(), MSG_NOSIGNAL);
  std::this_thread::sleep_for(100ms);  // the request is in flight: its head is half sent
  std::thread stopper([&] { app->server->stop(1500ms); });
  std::this_thread::sleep_for(100ms);
  const std::string rest = "\r\n";
  send(slow, rest.data(), rest.size(), MSG_NOSIGNAL);
  std::string got;
  std::array<char, 512> buf{};
  for (;;) {
    const ssize_t n = recv(slow, buf.data(), buf.size(), 0);
    if (n <= 0) {
      break;
    }
    got.append(buf.data(), static_cast<std::size_t>(n));
  }
  close(slow);
  stopper.join();
  CHECK(has(got, "200 OK"));
  CHECK_EQ(connect_to(port), -1);  // the listener is closed
}
