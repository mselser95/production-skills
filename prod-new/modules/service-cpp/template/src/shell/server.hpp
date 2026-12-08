// A minimal HTTP/1.1 server on POSIX sockets: one acceptor thread, a fixed pool of worker threads, a bounded queue of
// accepted connections (a full queue is answered 503 and closed), read and write deadlines on every connection, one
// request per connection. No third-party code. The handler is a function from Request to Response.
#pragma once

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <expected>
#include <functional>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "shell/router.hpp"

namespace service::shell {

struct ServerOptions {
  std::string host{"127.0.0.1"};
  std::uint16_t port{0};
  std::size_t workers{4};
  std::size_t queue_limit{64};
  std::chrono::milliseconds io_timeout{5000};
  /// Probes (`GET /healthz`, `GET /readyz`) are recognised by the first bytes of a connection and served by their own
  /// small pool and queue, so they never wait behind slow traffic. Only a connection whose COMPLETE head is already
  /// received (and small) is a probe candidate; the probe workers never read from the client, `probe_deadline` bounds
  /// only the one non-blocking-in-practice send of the answer. A client that has sent nothing yet is not held against
  /// the probe lane: it waits at most `triage_wait` in the triage thread, then joins the ordinary queue.
  std::size_t probe_workers{2};
  std::size_t probe_queue_limit{16};
  std::chrono::milliseconds probe_deadline{250};
  std::chrono::milliseconds triage_wait{200};
  /// Seams. `accept_fn(listen_fd)` replaces accept4 (tests inject descriptor exhaustion); `on_accept_error(errno,
  /// first_of_burst)` is called for every accept failure that makes the loop back off (EMFILE, ENFILE, ENOBUFS,
  /// ENOMEM).
  std::function<int(int)> accept_fn;
  std::function<void(int, bool)> on_accept_error;
  /// Test seams of the probe lane: `on_probe_begin` runs when a probe worker starts on a connection;
  /// `probe_consume_fn(fd, buf, len)` replaces the recv that consumes the already-peeked head (a short read must close
  /// the connection, never demote it).
  std::function<void()> on_probe_begin;
  /// Test seam: runs between the acceptor's read of the triage counter and its compare-exchange, to widen the window in
  /// which the triage thread's decrement can land (the counter must not drift whatever happens there).
  std::function<void()> on_admission_gap;
  std::function<long(int, char*, std::size_t)> probe_consume_fn;
};

using Handler = std::function<Response(const Request&)>;

/// The bytes of a complete response (status line, headers, body).
[[nodiscard]] std::string serialize(const Response& response);

class Server {
 public:
  /// Binds and listens, then starts the threads. The error names the failing call, never an address.
  [[nodiscard]] static std::expected<std::unique_ptr<Server>, std::string> start(const ServerOptions& options,
                                                                                 Handler handler);
  Server(const Server&) = delete;
  Server& operator=(const Server&) = delete;
  Server(Server&&) = delete;
  Server& operator=(Server&&) = delete;
  ~Server();

  [[nodiscard]] std::uint16_t port() const noexcept { return port_; }
  /// The most connections that may be in triage at once, counted in `pending_` AND in the triage thread's own batch:
  /// kMaxTriage with the full triage wait, plus kTriageOverflow that are held only `kOverflowWait` (a probe whose bytes
  /// are a moment behind its SYN still gets looked at while the cap is full). Past the sum a new connection skips
  /// triage: one immediate non-blocking look decides probe lane or ordinary queue (503 inline when full).
  static constexpr std::size_t kMaxTriage = 256;
  static constexpr std::size_t kTriageOverflow = 32;
  static constexpr std::size_t kTriageHardCap = kMaxTriage + kTriageOverflow;
  static constexpr std::chrono::milliseconds kOverflowWait{20};
  /// Connections in triage right now, and the highest number seen (test seams; both include the thread-local batch).
  [[nodiscard]] std::size_t triage_held() const noexcept { return in_triage_.load(); }
  [[nodiscard]] std::size_t triage_peak() const noexcept { return triage_peak_.load(); }
  /// The live counter itself, for the `svc_triage_pending` gauge.
  [[nodiscard]] const std::atomic<std::size_t>& triage_counter() const noexcept { return in_triage_; }
  /// Probe-lane answers STARTED: the count is taken just before the response is sent, so a send that then fails is still counted.
  /// Counted before, not after, because a client that has read the reply must already see the count (counting after the send
  /// raced the tests that compare it, 1 failure in 50 under TSan). It is a test seam only: nothing in production code reads it,
  /// and it is not exported as a metric.
  [[nodiscard]] std::uint64_t probe_lane_answered() const noexcept { return probe_answers_.load(); }
  /// Connections a probe worker TOOK (served, demoted or closed): the lane assignment itself, whatever became of the
  /// connection.
  [[nodiscard]] std::uint64_t probe_lane_taken() const noexcept { return probe_taken_.load(); }

  /// Stops accepting, lets in-flight requests finish for up to `grace`, then cuts the rest. Idempotent.
  void stop(std::chrono::milliseconds grace);

 private:
  Server(ServerOptions options, Handler handler, int listen_fd, std::uint16_t port);

  struct Pending {
    int fd{-1};
    std::chrono::steady_clock::time_point deadline;
    std::chrono::steady_clock::time_point recheck;
  };
  enum class Lane : unsigned char { Undecided, Probe, Ordinary };

  void accept_loop();
  void triage_loop();
  void worker_loop(bool probe_lane);
  void serve(int fd, std::chrono::milliseconds io_timeout);
  void enqueue_ordinary(int fd);
  void enqueue_probe(int fd);
  void reject_inline(int fd);
  enum class ProbeResult : unsigned char { Served, Demote, Close };
  ProbeResult serve_probe(int fd);
  static Lane classify(int fd);

  ServerOptions options_;
  Handler handler_;
  int listen_fd_;
  std::uint16_t port_;
  int wake_fd_{-1};
  std::atomic<bool> intake_stopped_{false};
  std::atomic<bool> stopping_{false};
  std::atomic<std::uint64_t> probe_answers_{0};
  std::atomic<std::uint64_t> probe_taken_{0};
  std::atomic<std::size_t> in_triage_{0};
  std::atomic<std::size_t> triage_peak_{0};
  std::mutex mutex_;
  std::condition_variable work_;
  std::condition_variable idle_;
  std::condition_variable probe_work_;
  std::deque<int> queue_;
  std::deque<int> probe_queue_;
  std::set<int> active_;
  std::mutex pending_mutex_;
  std::vector<Pending> pending_;
  std::thread acceptor_;
  std::thread triage_;
  std::vector<std::thread> workers_;
  std::vector<std::thread> probe_workers_;
  bool stopped_{false};
};

}  // namespace service::shell
