#include "shell/server.hpp"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <string_view>
#include <utility>

namespace service::shell {
namespace {

using Clock = std::chrono::steady_clock;
constexpr std::size_t kProbePeek = 1024;

const char* reason_phrase(int status) {
  switch (status) {
    case 200:
      return "OK";
    case 400:
      return "Bad Request";
    case 404:
      return "Not Found";
    case 405:
      return "Method Not Allowed";
    case 409:
      return "Conflict";
    case 413:
      return "Content Too Large";
    case 414:
      return "URI Too Long";
    case 417:
      return "Expectation Failed";
    case 431:
      return "Request Header Fields Too Large";
    case 501:
      return "Not Implemented";
    case 503:
      return "Service Unavailable";
    case 505:
      return "HTTP Version Not Supported";
    default:
      return "Internal Server Error";
  }
}

int remaining_ms(Clock::time_point deadline) {
  const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
  return left < 0 ? 0 : static_cast<int>(left);
}

// Waits until `fd` is ready for `events` or the deadline passes.
bool wait_fd(int fd, short events, Clock::time_point deadline) {
  pollfd p{fd, events, 0};
  for (;;) {
    const int ms = remaining_ms(deadline);
    const int rc = poll(&p, 1, ms);
    if (rc > 0) {
      return true;
    }
    if (rc == 0 || errno != EINTR) {
      return false;
    }
  }
}

bool send_all(int fd, std::string_view data, Clock::time_point deadline) {
  while (!data.empty()) {
    if (!wait_fd(fd, POLLOUT, deadline)) {
      return false;
    }
    const ssize_t n = send(fd, data.data(), data.size(), MSG_NOSIGNAL);
    if (n < 0) {
      if (errno == EINTR || errno == EAGAIN) {
        continue;
      }
      return false;
    }
    data.remove_prefix(static_cast<std::size_t>(n));
  }
  return true;
}

Response plain(int status, const char* body) {
  Response r;
  r.status = status;
  r.body = std::string(body) + "\n";
  return r;
}

}  // namespace

std::string serialize(const Response& response) {
  std::string out = "HTTP/1.1 " + std::to_string(response.status) + " " + reason_phrase(response.status) + "\r\n";
  out += "Content-Type: " + response.content_type + "\r\n";
  out += "Content-Length: " + std::to_string(response.body.size()) + "\r\n";
  if (!response.traceparent.empty()) {
    out += "traceparent: " + response.traceparent + "\r\n";
  }
  out += "Connection: close\r\n\r\n";
  out += response.body;
  return out;
}

std::expected<std::unique_ptr<Server>, std::string> Server::start(const ServerOptions& options, Handler handler) {
  const int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
  if (fd < 0) {
    return std::unexpected(std::string("socket failed"));
  }
  const int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(options.port);
  if (inet_pton(AF_INET, options.host.c_str(), &addr.sin_addr) != 1) {
    close(fd);
    return std::unexpected(std::string("host is not an IPv4 address"));
  }
  // NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast): the sockets API takes sockaddr*
  if (bind(fd, reinterpret_cast<const sockaddr*>(&addr), sizeof addr) != 0) {
    close(fd);
    return std::unexpected(std::string("bind failed"));
  }
  if (listen(fd, SOMAXCONN) != 0) {
    close(fd);
    return std::unexpected(std::string("listen failed"));
  }
  sockaddr_in bound{};
  socklen_t len = sizeof bound;
  // NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast): the sockets API takes sockaddr*
  if (getsockname(fd, reinterpret_cast<sockaddr*>(&bound), &len) != 0) {
    close(fd);
    return std::unexpected(std::string("getsockname failed"));
  }
  std::unique_ptr<Server> server(new Server(options, std::move(handler), fd, ntohs(bound.sin_port)));
  server->wake_fd_ = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  if (server->wake_fd_ < 0) {
    close(fd);
    return std::unexpected(std::string("eventfd failed"));
  }
  server->acceptor_ = std::thread([s = server.get()] { s->accept_loop(); });
  server->triage_ = std::thread([s = server.get()] { s->triage_loop(); });
  for (std::size_t i = 0; i < options.workers; ++i) {
    server->workers_.emplace_back([s = server.get()] { s->worker_loop(false); });
  }
  for (std::size_t i = 0; i < options.probe_workers; ++i) {
    server->probe_workers_.emplace_back([s = server.get()] { s->worker_loop(true); });
  }
  return server;
}

Server::Server(ServerOptions options, Handler handler, int listen_fd, std::uint16_t port)
    : options_(std::move(options)), handler_(std::move(handler)), listen_fd_(listen_fd), port_(port) {}

Server::~Server() {
  stop(std::chrono::milliseconds(0));
}

// Best effort, never blocks: one non-blocking send of a canned 503 on a fresh socket, then close.
void Server::reject_inline(int fd) {
  const std::string busy = serialize(plain(503, "busy"));
  send(fd, busy.data(), busy.size(), MSG_DONTWAIT | MSG_NOSIGNAL);
  close(fd);
}

void Server::enqueue_ordinary(int fd) {
  bool queued = false;
  bool closing = false;
  {
    const std::lock_guard lock(mutex_);
    closing = stopping_.load();  // after stop() cleared the queues nothing would ever close a connection queued now
    if (!closing && queue_.size() < options_.queue_limit) {
      queue_.push_back(fd);
      queued = true;
    }
  }
  if (queued) {
    work_.notify_one();
  } else if (closing) {
    close(fd);
  } else {
    reject_inline(fd);
  }
}

// A full probe queue is not a reason to lose the connection: it falls back to the ordinary queue (and, if that is full
// too, is answered 503 inline). The probe workers never wait on a client, so the probe queue drains at CPU speed.
void Server::enqueue_probe(int fd) {
  bool queued = false;
  {
    const std::lock_guard lock(mutex_);
    if (probe_queue_.size() < options_.probe_queue_limit) {
      probe_queue_.push_back(fd);
      queued = true;
    }
  }
  if (queued) {
    probe_work_.notify_one();
  } else {
    enqueue_ordinary(fd);
  }
}

void Server::accept_loop() {
  bool in_burst = false;
  while (!intake_stopped_.load()) {
    pollfd p{listen_fd_, POLLIN, 0};
    const int rc = poll(&p, 1, 100);
    if (rc <= 0) {
      continue;
    }
    // Drain what is queued (the listening socket is non-blocking): one poll() per batch, not per connection, so a flood
    // of connections does not overflow the kernel's accept backlog just because the loop is slow.
    for (int batch = 0; batch < 64 && !intake_stopped_.load(); ++batch) {
      const int fd =
          options_.accept_fn ? options_.accept_fn(listen_fd_) : accept4(listen_fd_, nullptr, nullptr, SOCK_CLOEXEC);
      if (fd < 0) {
        const int err = errno;
        if (err == EMFILE || err == ENFILE || err == ENOBUFS || err == ENOMEM) {
          // Out of descriptors or memory: the pending connection stays in the backlog, so poll() would return at once
          // and the loop would spin. Back off for a bounded 100 ms, count the failure, log once per burst.
          if (options_.on_accept_error) {
            options_.on_accept_error(err, !in_burst);
          }
          in_burst = true;
          std::this_thread::sleep_for(std::chrono::milliseconds(100));
        }
        break;
      }
      in_burst = false;
      // Admission is ONE atomic step against the triage thread's concurrent fetch_sub: a compare-exchange loop, never a
      // load and a store (a decrement landing between them would be overwritten and the counter would drift up for
      // good). Every connection still in triage counts, whether it waits in pending_ or in the triage thread's batch.
      bool pend = false;
      std::size_t held = in_triage_.load();
      while (held < kTriageHardCap) {
        if (options_.on_admission_gap) {
          options_.on_admission_gap();
        }
        if (in_triage_.compare_exchange_weak(held, held + 1)) {
          ++held;
          pend = true;
          break;
        }
      }
      if (pend) {
        std::size_t peak = triage_peak_.load();
        while (held > peak && !triage_peak_.compare_exchange_weak(peak, held)) {
        }
        const auto wait =
            held <= kMaxTriage ? options_.triage_wait : std::min<Clock::duration>(options_.triage_wait, kOverflowWait);
        const std::lock_guard lock(pending_mutex_);
        pending_.push_back(Pending{fd, Clock::now() + wait, Clock::time_point{}});
      }
      if (pend) {
        const std::uint64_t one = 1;
        (void)write(wake_fd_, &one, sizeof one);  // wakes the triage thread: it sleeps until a connection or a deadline
      } else if (classify(fd) == Lane::Probe) {
        enqueue_probe(
            fd);  // over the cap: one immediate, non-blocking look, so a real probe is not queued behind the burst
      } else {
        enqueue_ordinary(fd);
      }
    }
  }
}

// A connection is a probe ONLY when its complete head (request line, headers, blank line) is already in the kernel
// buffer and small: then the probe worker never waits for the client. A probe-looking prefix with no blank line yet
// stays undecided; the triage deadline then sends it to the ORDINARY lane, never to the probe lane.
Server::Lane Server::classify(int fd) {
  std::array<char, kProbePeek> buf{};
  const ssize_t n = recv(fd, buf.data(), buf.size(), MSG_PEEK | MSG_DONTWAIT);
  if (n < 0) {
    return (errno == EAGAIN || errno == EINTR) ? Lane::Undecided : Lane::Ordinary;
  }
  if (n == 0) {
    return Lane::Ordinary;  // the peer closed: the worker finds out and closes
  }
  const std::string_view seen(buf.data(), static_cast<std::size_t>(n));
  for (const std::string_view probe : {std::string_view("GET /healthz"), std::string_view("GET /readyz")}) {
    if (seen.starts_with(probe)) {
      if (seen.find("\r\n\r\n") != std::string_view::npos) {
        return Lane::Probe;
      }
      return seen.size() == buf.size() ? Lane::Ordinary : Lane::Undecided;
    }
    if (seen.size() < probe.size() && probe.starts_with(seen)) {
      return Lane::Undecided;  // a prefix of a probe line: wait for the rest
    }
  }
  return Lane::Ordinary;
}

// The probe lane parses with the real parser and serves ONLY an exact probe: GET /healthz or GET /readyz, no query, no
// body, nothing after the blank line. Anything else is handed to the ordinary lane untouched (the bytes were only
// peeked), where every limit and route rule applies. It never reads from the client: the bytes are already here.
Server::ProbeResult Server::serve_probe(int fd) {
  if (options_.on_probe_begin) {
    options_.on_probe_begin();
  }
  std::array<char, kProbePeek> buf{};
  const ssize_t n = recv(fd, buf.data(), buf.size(), MSG_PEEK | MSG_DONTWAIT);
  if (n <= 0) {
    return ProbeResult::Demote;  // nothing was consumed
  }
  const auto len = static_cast<std::size_t>(n);
  const ParseResult parsed = parse_request(std::string_view(buf.data(), len));
  const auto* complete = std::get_if<Complete>(&parsed);
  if (complete == nullptr || complete->head_bytes != len || complete->request.method != "GET" ||
      complete->request.content_length != 0 || !complete->request.query.empty() ||
      (complete->request.path != "/healthz" && complete->request.path != "/readyz")) {
    return ProbeResult::Demote;  // only peeked: the ordinary lane sees the whole request
  }
  const long got = options_.probe_consume_fn ? options_.probe_consume_fn(fd, buf.data(), len)
                                             : recv(fd, buf.data(), len, MSG_DONTWAIT);
  if (got != n) {
    return ProbeResult::Close;  // a partly consumed head must never be handed on: the ordinary parser would see a
                                // truncated request
  }
  ++probe_answers_;  // counted BEFORE the answer leaves: a client that sees the reply must also see the count
  send_all(fd, serialize(handler_(complete->request)), Clock::now() + options_.probe_deadline);
  shutdown(fd, SHUT_WR);
  return ProbeResult::Served;
}

// The triage thread owns connections that have not shown a complete head yet. It never blocks on one of them and it
// never wakes without a reason: it sleeps in poll() until a connection arrives (the eventfd), a socket becomes
// readable, or the earliest triage deadline / re-check time passes.
void Server::triage_loop() {
  std::vector<Pending> batch;
  while (!intake_stopped_.load()) {
    {
      const std::lock_guard lock(pending_mutex_);
      batch.insert(batch.end(), pending_.begin(), pending_.end());
      pending_.clear();
    }
    const auto now = Clock::now();
    std::vector<pollfd> fds;
    fds.reserve(batch.size() + 1);
    fds.push_back(pollfd{wake_fd_, POLLIN, 0});
    auto wake_at = Clock::time_point::max();
    for (const Pending& pn : batch) {
      const bool wait_for_data = now >= pn.recheck;  // a half-sent line is readable at once: do not poll it in a loop
      fds.push_back(pollfd{pn.fd, static_cast<short>(wait_for_data ? POLLIN : 0), 0});
      wake_at = std::min(wake_at, pn.deadline);
      if (!wait_for_data) {
        wake_at = std::min(wake_at, pn.recheck);
      }
    }
    int timeout_ms = -1;
    if (wake_at != Clock::time_point::max()) {
      timeout_ms = static_cast<int>(
          std::chrono::ceil<std::chrono::milliseconds>(std::max(wake_at - now, Clock::duration::zero())).count());
    }
    poll(fds.data(), fds.size(), timeout_ms);
    if (fds[0].revents != 0) {
      std::uint64_t drained = 0;
      (void)read(wake_fd_, &drained, sizeof drained);
    }
    const auto after = Clock::now();
    std::vector<Pending> keep;
    for (std::size_t i = 0; i < batch.size(); ++i) {
      Pending pn = batch[i];
      Lane lane = Lane::Undecided;
      if (fds[i + 1].revents != 0) {
        lane = classify(pn.fd);
        if (lane == Lane::Undecided) {
          pn.recheck = after + std::chrono::milliseconds(5);
        }
      }
      if (lane == Lane::Undecided && after >= pn.deadline) {
        lane = Lane::Ordinary;
      }
      if (lane == Lane::Probe) {
        in_triage_.fetch_sub(1);
        enqueue_probe(pn.fd);
      } else if (lane == Lane::Ordinary) {
        in_triage_.fetch_sub(1);
        enqueue_ordinary(pn.fd);
      } else {
        keep.push_back(pn);
      }
    }
    batch.swap(keep);
  }
  for (const Pending& pn : batch) {
    in_triage_.fetch_sub(1);
    enqueue_ordinary(pn.fd);  // still undecided at shutdown: the ordinary lane serves it within the grace period
  }
}

void Server::worker_loop(bool probe_lane) {
  std::deque<int>& queue = probe_lane ? probe_queue_ : queue_;
  std::condition_variable& cv = probe_lane ? probe_work_ : work_;
  for (;;) {
    int fd = -1;
    {
      std::unique_lock lock(mutex_);
      cv.wait(lock, [&] { return !queue.empty() || stopping_.load(); });
      if (queue.empty()) {
        return;  // stopping and nothing left to serve
      }
      fd = queue.front();
      queue.pop_front();
      active_.insert(fd);
    }
    bool demote = false;
    if (probe_lane) {
      ++probe_taken_;
      demote = serve_probe(fd) == ProbeResult::Demote;
    } else {
      serve(fd, options_.io_timeout);
    }
    {
      const std::lock_guard lock(mutex_);
      active_.erase(fd);
    }
    if (demote) {
      enqueue_ordinary(fd);  // not an exact probe: the ordinary lane applies every limit
    } else {
      close(fd);
    }
    idle_.notify_all();
  }
}

void Server::serve(int fd, std::chrono::milliseconds io_timeout) {
  const auto deadline = Clock::now() + io_timeout;
  std::string buffer;
  std::array<char, 2048> chunk{};
  ParseResult parsed = NeedMore{};
  for (;;) {
    parsed = parse_request(buffer);
    if (!std::holds_alternative<NeedMore>(parsed)) {
      break;
    }
    if (!wait_fd(fd, POLLIN, deadline)) {
      return;  // a slow or silent client: closed without a response
    }
    const ssize_t n = recv(fd, chunk.data(), chunk.size(), 0);
    if (n == 0) {
      return;
    }
    if (n < 0) {
      if (errno == EINTR || errno == EAGAIN) {
        continue;
      }
      return;
    }
    buffer.append(chunk.data(), static_cast<std::size_t>(n));
  }
  Response response;
  if (const auto* error = std::get_if<ParseError>(&parsed)) {
    response = plain(error->status, error->reason.c_str());
  } else {
    const auto& complete = std::get<Complete>(parsed);
    std::size_t have = buffer.size() - complete.head_bytes;
    while (have < complete.request.content_length) {  // the body is read and discarded within the same deadline
      if (!wait_fd(fd, POLLIN, deadline)) {
        return;
      }
      const ssize_t n = recv(fd, chunk.data(), chunk.size(), 0);
      const bool retry = n < 0 && (errno == EINTR || errno == EAGAIN);
      if (n == 0 || (n < 0 && !retry)) {
        return;
      }
      if (n > 0) {
        have += static_cast<std::size_t>(n);
      }
    }
    response = handler_(complete.request);
  }
  send_all(fd, serialize(response), Clock::now() + io_timeout);
  shutdown(fd, SHUT_WR);
}

void Server::stop(std::chrono::milliseconds grace) {
  {
    const std::lock_guard lock(mutex_);
    if (stopped_) {
      return;
    }
    stopped_ = true;
  }
  intake_stopped_.store(true);  // the acceptor and the triage thread stop first, so nothing they hold is lost
  {
    const std::uint64_t one = 1;
    (void)write(wake_fd_, &one, sizeof one);
  }
  if (acceptor_.joinable()) {
    acceptor_.join();
  }
  if (triage_.joinable()) {
    triage_.join();
  }
  close(listen_fd_);
  close(wake_fd_);
  {
    std::vector<Pending> left;
    {
      const std::lock_guard lock(pending_mutex_);
      left.swap(pending_);
    }
    for (const Pending& pn : left) {
      in_triage_.fetch_sub(1);
      enqueue_ordinary(pn.fd);
    }
  }
  stopping_.store(true);
  work_.notify_all();
  probe_work_.notify_all();
  {
    std::unique_lock lock(mutex_);
    idle_.wait_for(lock, grace, [this] { return queue_.empty() && probe_queue_.empty() && active_.empty(); });
    for (const int fd : active_) {
      shutdown(fd, SHUT_RDWR);  // past the grace period: cut what is still running
    }
    for (const int fd : queue_) {
      close(fd);
    }
    for (const int fd : probe_queue_) {
      close(fd);
    }
    queue_.clear();
    probe_queue_.clear();
  }
  work_.notify_all();
  probe_work_.notify_all();
  for (std::thread& w : workers_) {
    if (w.joinable()) {
      w.join();
    }
  }
  for (std::thread& w : probe_workers_) {
    if (w.joinable()) {
      w.join();
    }
  }
}

}  // namespace service::shell
