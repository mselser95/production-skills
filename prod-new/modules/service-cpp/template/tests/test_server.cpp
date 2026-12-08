// The server over real loopback sockets: the composed surface, the limits on the wire, timeouts, concurrency (this
// file is what the ThreadSanitizer run exists for) and the graceful stop.
#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <functional>
#include <iterator>
#include <set>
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

  explicit App(std::chrono::milliseconds io = 1000ms, const std::function<void(shell::ServerOptions&)>& tweak = {}) {
    shell::ServerOptions opt;
    opt.io_timeout = io;
    opt.workers = 4;
    if (tweak) {
      tweak(opt);
    }
    auto s = shell::Server::start(opt, [this](const shell::Request& r) { return router.handle(r); });
    CHECK(s.has_value());
    server = std::move(*s);
  }
  [[nodiscard]] std::uint16_t port() const { return server->port(); }
};

bool has(const std::string& haystack, const std::string& needle) {
  return haystack.find(needle) != std::string::npos;
}

// Polls `done` until it holds or `limit` passes: quiescence is waited for, never guessed with a fixed sleep (a loaded
// machine is slow).
template <typename Pred>
bool wait_until(Pred done, std::chrono::milliseconds limit = 5000ms) {
  const auto end = std::chrono::steady_clock::now() + limit;
  while (!done()) {
    if (std::chrono::steady_clock::now() >= end) {
      return false;
    }
    std::this_thread::sleep_for(5ms);
  }
  return true;
}

long long ms_since(std::chrono::steady_clock::time_point t) {
  return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t).count();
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
  CHECK_EQ(*app.ledger.balance(), static_cast<std::int64_t>(2) * kThreads * kEach);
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

TEST(accept_failures_back_off_are_counted_and_the_listener_recovers) {
  std::atomic<int> calls{0};
  std::atomic<int> errors{0};
  std::atomic<int> bursts{0};
  std::atomic<bool> exhausted{true};
  App app(2000ms, [&](shell::ServerOptions& o) {
    o.accept_fn = [&](int listen_fd) {
      ++calls;
      if (exhausted.load()) {
        errno = EMFILE;  // the descriptor table is full
        return -1;
      }
      return accept4(listen_fd, nullptr, nullptr, SOCK_CLOEXEC);
    };
    o.on_accept_error = [&](int err, bool first) {
      if (err == EMFILE) {
        ++errors;
      }
      if (first) {
        ++bursts;
      }
    };
  });
  const int client = connect_to(app.port());  // stays in the backlog: poll() is readable until it is accepted
  CHECK(client >= 0);
  std::this_thread::sleep_for(700ms);
  const int during = calls.load();
  CHECK_MSG(during >= 2 && during <= 12,
            "accept attempts in 700 ms: " + std::to_string(during));  // a spin makes thousands
  CHECK_EQ(errors.load(), during);
  CHECK_EQ(bursts.load(), 1);  // logged once per burst, not per attempt
  exhausted = false;
  const std::string request = "GET /healthz HTTP/1.1\r\nHost: x\r\n\r\n";
  send(client, request.data(), request.size(), MSG_NOSIGNAL);
  std::string got;
  std::array<char, 512> buf{};
  for (;;) {
    const ssize_t n = recv(client, buf.data(), buf.size(), 0);
    if (n <= 0) {
      break;
    }
    got.append(buf.data(), static_cast<std::size_t>(n));
  }
  close(client);
  CHECK(has(got, "200 OK"));  // descriptors are back: the waiting connection is served
}

TEST(probes_answer_while_every_worker_and_the_queue_are_held_by_slow_clients) {
  App app(3000ms, [](shell::ServerOptions& o) {
    o.workers = 2;
    o.queue_limit = 4;
  });
  std::vector<int> slow;
  for (int i = 0; i < 9; ++i) {  // 2 workers + 4 queue slots + 3 more: everything is taken or refused
    slow.push_back(connect_to(app.port()));
  }
  std::this_thread::sleep_for(500ms);
  const std::uint64_t answered0 = app.server->probe_lane_answered();
  const std::uint64_t taken0 = app.server->probe_lane_taken();
  const auto start = std::chrono::steady_clock::now();
  const std::string health = get(app.port(), "/healthz");
  const std::string ready = get(app.port(), "/readyz");
  const auto took = std::chrono::steady_clock::now() - start;
  CHECK(has(health, "200 OK"));
  CHECK(has(ready, "HTTP/1.1 503"));  // not recovered in this test, and it ANSWERS
  // the LANE is asserted, not the clock: both probes were served by the probe workers, never queued behind the slow
  // clients
  CHECK_EQ(app.server->probe_lane_answered(), answered0 + 2);
  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 2);  // and nothing else was ever handed to a probe worker
  std::printf("probes behind %zu slow clients took %lld ms\n", slow.size(),
              static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(took).count()));
  for (const int fd : slow) {
    close(fd);
  }
}

TEST(a_silent_or_half_sent_connection_stalls_neither_accepting_nor_the_next_probe) {
  App app(3000ms);
  const std::uint64_t answered0 = app.server->probe_lane_answered();
  const std::uint64_t taken0 =
      app.server->probe_lane_taken();  // before the half-sent line exists: it must never be taken
  const int idle = connect_to(app.port());
  const int half = connect_to(app.port());
  const std::string partial = "GET /healthz";
  send(half, partial.data(), partial.size(), MSG_NOSIGNAL);  // a probe line that never ends
  std::this_thread::sleep_for(100ms);
  const auto start = std::chrono::steady_clock::now();
  CHECK(has(get(app.port(), "/healthz"), "200 OK"));
  CHECK(has(get(app.port(), "/healthz"), "200 OK"));
  std::printf("two probes beside a silent and a half-sent connection took %lld ms\n", ms_since(start));
  // the LANE is asserted, not the clock: exactly the two real probes were served by the probe workers, and the
  // half-sent line left triage for the ORDINARY lane (it never reached a probe worker, which it would have held)
  CHECK_EQ(app.server->probe_lane_answered(), answered0 + 2);
  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 2);  // and nothing else was ever handed to a probe worker
  CHECK(wait_until([&] { return app.server->triage_held() == 0; }));
  CHECK_EQ(app.server->probe_lane_answered(), answered0 + 2);
  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 2);  // and nothing else was ever handed to a probe worker
  close(idle);
  close(half);
}

namespace {

std::string probe_request(const std::string& path) {
  return "GET " + path + " HTTP/1.1\r\nHost: x\r\n\r\n";
}

}  // namespace

TEST(connections_that_send_a_probe_prefix_and_stall_do_not_starve_a_real_probe) {
  App app(3000ms);
  std::vector<int> stallers;
  for (int i = 0; i < 24; ++i) {
    const int fd = connect_to(app.port());
    const std::string prefix = "GET /healthz";
    send(fd, prefix.data(), prefix.size(), MSG_NOSIGNAL);
    stallers.push_back(fd);
  }
  // 25 probes spread over about 2.5 s (longer than the triage wait): a COUNT of probes, not a time window. Each must be
  // answered 200 AND be served by a probe worker; latency is printed, never asserted.
  const std::uint64_t answered0 = app.server->probe_lane_answered();
  const std::uint64_t taken0 = app.server->probe_lane_taken();
  long long worst = 0;
  int answered = 0;
  for (int i = 0; i < 25; ++i) {
    const auto t = std::chrono::steady_clock::now();
    if (has(roundtrip(app.port(), probe_request("/healthz")), "200 OK")) {
      ++answered;
    }
    worst = std::max(worst, ms_since(t));
    std::this_thread::sleep_for(100ms);
  }
  CHECK_MSG(answered == 25, "answered " + std::to_string(answered) + " of 25 probes");
  // the LANE is asserted, not the clock: all 25 were served by the probe workers (none sat behind the 24 stallers); the
  // worst latency is printed for the log
  CHECK_EQ(app.server->probe_lane_answered(), answered0 + 25);
  CHECK_EQ(app.server->probe_lane_taken(), taken0 + 25);  // the 24 stallers never reached a probe worker
  std::printf("25 probes beside 24 stallers: worst latency %lld ms\n", worst);
  for (const int fd : stallers) {
    close(fd);
  }
}

TEST(a_flood_of_complete_probes_does_not_stop_real_probes_or_ordinary_traffic) {
  App app(3000ms);
  CHECK(app.ledger.recover({}).has_value());
  // Each flooder has ONE connection in flight (it reads the answer before the next connect): at most kFlooders
  // connections can sit in the listen backlog, far below its size, so the test never depends on a kernel backlog
  // overflow or a SYN retransmit.
  constexpr int kFlooders = 3;
  std::atomic<bool> stop{false};
  std::atomic<long> flooded{0};
  std::vector<std::thread> flooders;
  for (int t = 0; t < kFlooders; ++t) {
    flooders.emplace_back([&] {
      const std::string req = probe_request("/healthz");
      while (!stop.load()) {
        const int fd = connect_to(app.port());
        if (fd >= 0) {
          send(fd, req.data(), req.size(), MSG_NOSIGNAL);
          std::array<char, 256> sink{};
          while (recv(fd, sink.data(), sink.size(), 0) > 0) {  // reads the answer: one connection in flight per flooder
          }
          close(fd);
          ++flooded;
        }
      }
    });
  }
  long long worst = 0;
  int ok = 0;
  int answered = 0;
  int ordinary_ok = 0;
  int slow = 0;
  for (int i = 0; i < 30; ++i) {
    const auto t = std::chrono::steady_clock::now();
    const std::string r = roundtrip(app.port(), probe_request("/readyz"));
    const long long took = ms_since(t);
    worst = std::max(worst, took);
    slow += took > 500 ? 1 : 0;
    answered += has(r, "HTTP/1.1 ") ? 1 : 0;
    ok += has(r, "200 OK") ? 1 : 0;
    ordinary_ok += has(post(app.port(), "/deposit?id=f" + std::to_string(i) + "&amount=1"), "applied") ? 1 : 0;
    std::this_thread::sleep_for(40ms);
  }
  stop = true;
  for (auto& th : flooders) {
    th.join();
  }
  std::printf("flood: %ld fake probes, 30 real probes, worst latency %lld ms, %d over 500 ms, %d ok, %d ordinary ok\n",
              flooded.load(), worst, slow, ok, ordinary_ok);
  // The invariant that matters, asserted strictly: EVERY real probe is answered, and all but at most two with 200 (the
  // rest 503 busy when a momentary overflow of the probe queue and the ordinary queue shed a connection inline).
  // Latency and the ordinary-traffic count are PRINTED, not asserted: they depend on the machine and a regression shows
  // in the log line above.
  CHECK_MSG(answered == 30, "answered " + std::to_string(answered) + " of 30");
  CHECK_MSG(ok >= 28, "200 OK " + std::to_string(ok) + " of 30");
}

TEST(a_probe_that_arrives_in_two_segments_is_answered) {
  App app(3000ms);
  const int fd = connect_to(app.port());
  const std::string first = "GET /healthz HT";
  send(fd, first.data(), first.size(), MSG_NOSIGNAL);
  std::this_thread::sleep_for(60ms);  // inside the triage wait
  const std::string rest = "TP/1.1\r\nHost: x\r\n\r\n";
  send(fd, rest.data(), rest.size(), MSG_NOSIGNAL);
  std::string got;
  std::array<char, 512> buf{};
  for (;;) {
    const ssize_t n = recv(fd, buf.data(), buf.size(), 0);
    if (n <= 0) {
      break;
    }
    got.append(buf.data(), static_cast<std::size_t>(n));
  }
  close(fd);
  CHECK(has(got, "200 OK"));
}

TEST(only_an_exact_complete_probe_is_served_by_the_probe_lane) {
  App app(3000ms);
  CHECK(app.ledger.recover({}).has_value());
  CHECK_EQ(app.server->probe_lane_answered(), std::uint64_t{0});
  CHECK(has(roundtrip(app.port(), probe_request("/healthzXYZ")), "404"));
  CHECK(has(roundtrip(app.port(), probe_request("/healthz/../balance")), "404"));
  CHECK(has(roundtrip(app.port(), "POST /healthz HTTP/1.1\r\nContent-Length: 0\r\n\r\n"), "405"));
  CHECK(has(roundtrip(app.port(), "GET /healthz?x=1 HTTP/1.1\r\n\r\n"), "200 OK"));
  CHECK(has(roundtrip(app.port(), "GET /healthz HTTP/1.1\r\nContent-Length: 4\r\n\r\nabcd"), "200 OK"));
  CHECK(has(roundtrip(app.port(), "GET /healthz HTTP/1.1\r\nX: " + std::string(9000, 'a') + "\r\n\r\n"), "431"));
  CHECK(has(roundtrip(app.port(), "GET /healthz HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), "501"));
  CHECK_EQ(app.server->probe_lane_answered(),
           std::uint64_t{0});  // every shape above went through the ordinary lane and its limits
  CHECK(has(roundtrip(app.port(), probe_request("/healthz")), "200 OK"));
  CHECK(has(roundtrip(app.port(), probe_request("/readyz")), "200 OK"));
  CHECK_EQ(app.server->probe_lane_answered(), std::uint64_t{2});
}

namespace {

// The descriptors of this process that are sockets or eventfds (what the server owns), read from /proc/self/fd. A set
// comparison, not a count: a descriptor the runtime opens lazily (a sanitizer, stdio) is not a socket and cannot break
// it.
std::set<int> server_descriptors() {
  std::set<int> out;
  for (int fd = 0; fd < 4096; ++fd) {
    std::array<char, 64> target{};
    const std::string link = "/proc/self/fd/" + std::to_string(fd);
    const ssize_t n = readlink(link.c_str(), target.data(), target.size() - 1);
    if (n > 0) {
      const std::string what(target.data(), static_cast<std::size_t>(n));
      if (what.starts_with("socket:") || what.find("[eventfd]") != std::string::npos) {
        out.insert(fd);
      }
    }
  }
  return out;
}

std::string describe(const std::set<int>& fds) {
  std::string out;
  for (const int fd : fds) {
    out += std::to_string(fd) + " ";
  }
  return out;
}

// the members of `after` that were not in `before`: sockets and eventfds that appeared and were never closed
std::set<int> appeared(const std::set<int>& before, const std::set<int>& after) {
  std::set<int> out;
  std::ranges::set_difference(after, before, std::inserter(out, out.begin()));
  return out;
}

}  // namespace

TEST(connections_waiting_in_triage_are_capped_and_the_descriptors_come_back) {
  App app(3000ms);
  const std::set<int> baseline = server_descriptors();  // the listener and the wake descriptor of the running server
  constexpr int kBurst = 700;  // far beyond kMaxTriage, opened faster than the 200 ms triage wait
  std::vector<int> silent;
  for (int i = 0; i < kBurst; ++i) {
    silent.push_back(connect_to(app.port()));
  }
  std::this_thread::sleep_for(100ms);  // inside the triage wait: the first 256 are still held
  CHECK_MSG(app.server->triage_held() <= shell::Server::kTriageHardCap,
            "held " + std::to_string(app.server->triage_held()));
  const auto t = std::chrono::steady_clock::now();
  CHECK(has(get(app.port(), "/healthz"), "200 OK"));  // a real probe during the burst, over the cap
  CHECK_MSG(ms_since(t) < 1000, "probe took " + std::to_string(ms_since(t)) + " ms");
  // the excess was refused inline (503 busy) by the ordinary path, not held: count the clients that already got an
  // answer
  int refused = 0;
  for (const int fd : silent) {
    std::array<char, 64> buf{};
    pollfd p{fd, POLLIN, 0};
    if (poll(&p, 1, 0) > 0 && recv(fd, buf.data(), buf.size(), MSG_DONTWAIT) > 0 &&
        has(std::string(buf.data(), 12), "HTTP/1.1 503")) {
      ++refused;
    }
  }
  CHECK_MSG(refused >= 200, "refused inline: " + std::to_string(refused));
  CHECK(wait_until([&] { return app.server->triage_held() == 0; }));  // past the triage wait: everything left triage
  CHECK_MSG(app.server->triage_peak() <= shell::Server::kTriageHardCap,
            "peak " + std::to_string(app.server->triage_peak()));
  for (const int fd : silent) {
    close(fd);
  }
  std::this_thread::sleep_for(1500ms);  // workers see the closed peers and close their ends
  const std::set<int> leaked = appeared(baseline, server_descriptors());
  CHECK_MSG(leaked.empty(), "sockets still open after the burst: " + describe(leaked));
}

TEST(a_short_read_while_consuming_a_probe_closes_the_connection_never_demotes_it) {
  App app(3000ms, [](shell::ServerOptions& o) {
    // the peeked head is len bytes; this consume reads one byte less, as a racing reader or a kernel quirk could
    o.probe_consume_fn = [](int fd, char* buf, std::size_t len) { return recv(fd, buf, len - 1, MSG_DONTWAIT); };
  });
  const auto started = std::chrono::steady_clock::now();
  const std::string got = roundtrip(app.port(), probe_request("/healthz"));
  CHECK_MSG(got.empty(), "a partly consumed probe was answered: " + got.substr(0, 40));  // closed, no response
  // closed at once: a demoted connection would sit in the ordinary lane with a truncated head until the 3 s read
  // deadline
  CHECK_MSG(ms_since(started) < 1000, "closed after " + std::to_string(ms_since(started)) + " ms");
  CHECK_EQ(app.server->probe_lane_answered(), std::uint64_t{0});
  CHECK(has(roundtrip(app.port(), "GET /nothing HTTP/1.1\r\n\r\n"), "404"));  // the server is fine
}

TEST(a_connection_demoted_by_a_busy_probe_worker_after_stop_is_closed_not_leaked) {
  std::atomic<bool> inside{false};
  std::atomic<bool> release{false};
  const std::set<int> before = server_descriptors();  // none of the server's yet
  auto app = std::make_unique<App>(3000ms, [&](shell::ServerOptions& o) {
    o.probe_workers = 1;
    o.on_probe_begin = [&] {
      inside = true;
      while (!release.load()) {
        std::this_thread::sleep_for(5ms);
      }
    };
  });
  const int client = connect_to(app->port());
  // a complete head with bytes after it: a probe candidate that the probe lane refuses, so it is DEMOTED
  const std::string request = "GET /healthz HTTP/1.1\r\n\r\nEXTRA";
  send(client, request.data(), request.size(), MSG_NOSIGNAL);
  for (int i = 0; i < 400 && !inside.load(); ++i) {
    std::this_thread::sleep_for(5ms);
  }
  CHECK(inside.load());
  std::thread stopper([&] { app->server->stop(0ms); });  // zero grace: the busy worker outlives the queues' clearing
  std::this_thread::sleep_for(300ms);
  release = true;  // now the worker demotes its connection into a stopped server
  stopper.join();
  close(client);
  std::this_thread::sleep_for(300ms);
  // every socket and eventfd the server owned (listener, wake descriptor, the accepted connection) is closed: nothing
  // of that kind is open that was not open before the server existed
  const std::set<int> leaked = appeared(before, server_descriptors());
  CHECK_MSG(leaked.empty(), "descriptors the stopped server still holds: " + describe(leaked));
}

TEST(the_triage_counter_does_not_drift_under_concurrent_admissions_and_exits) {
  // Every connection below classifies at once (not a probe), so the acceptor admits and the triage thread releases
  // thousands of times at the same moment. The seam widens the window between the acceptor's read and its
  // compare-exchange.
  App app(3000ms, [](shell::ServerOptions& o) { o.on_admission_gap = [] { std::this_thread::yield(); }; });
  CHECK(app.ledger.recover({}).has_value());
  std::vector<std::thread> clients;
  for (int t = 0; t < 2; ++t) {
    clients.emplace_back([&] {
      const std::string request = "GET /nothing HTTP/1.1\r\n\r\n";
      for (int i = 0; i < 2500; ++i) {
        const int fd = connect_to(app.port());
        if (fd >= 0) {
          send(fd, request.data(), request.size(), MSG_NOSIGNAL);
          close(fd);
        }
      }
    });
  }
  for (auto& c : clients) {
    c.join();
  }
  // Quiescence: the counter is 0 AND stays 0 for 600 ms (longer than the triage wait), so connections still waiting in
  // the listen backlog to be accepted cannot be mistaken for a settled server. A counter that never returns to 0 is the
  // drift.
  bool settled = false;
  for (int round = 0; round < 8 && !settled; ++round) {
    if (wait_until([&] { return app.server->triage_held() == 0; })) {
      std::this_thread::sleep_for(600ms);
      settled = app.server->triage_held() == 0;
    }
  }
  CHECK_MSG(settled, "the triage counter drifted to " + std::to_string(app.server->triage_held()));
  // and the triage lane still admits: a real silent connection is HELD in triage (counter 1), not sent over the cap
  const int silent = connect_to(app.port());
  CHECK_MSG(wait_until([&] { return app.server->triage_held() == 1; }, 2000ms),
            "a silent connection is not held in triage: " + std::to_string(app.server->triage_held()));
  close(silent);
  CHECK(wait_until([&] { return app.server->triage_held() == 0; }));
}
