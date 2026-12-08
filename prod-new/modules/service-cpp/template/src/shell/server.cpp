#include "shell/server.hpp"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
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
constexpr std::size_t kMaxPending = 256;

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
  const int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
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
  if (listen(fd, 128) != 0) {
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

void Server::enqueue_ordinary(int fd) {
  bool queued = false;
  {
    const std::lock_guard lock(mutex_);
    if (queue_.size() < options_.queue_limit) {
      queue_.push_back(fd);
      queued = true;
    }
  }
  if (queued) {
    work_.notify_one();
  } else {
    const std::string busy = serialize(plain(503, "busy"));
    send_all(fd, busy, Clock::now() + std::chrono::milliseconds(200));
    close(fd);
  }
}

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
    close(fd);
  }
}

void Server::accept_loop() {
  bool in_burst = false;
  while (!stopping_.load()) {
    pollfd p{listen_fd_, POLLIN, 0};
    const int rc = poll(&p, 1, 100);
    if (rc <= 0) {
      continue;
    }
    const int fd =
        options_.accept_fn ? options_.accept_fn(listen_fd_) : accept4(listen_fd_, nullptr, nullptr, SOCK_CLOEXEC);
    if (fd < 0) {
      const int err = errno;
      if (err == EMFILE || err == ENFILE || err == ENOBUFS || err == ENOMEM) {
        // Out of descriptors or memory: the pending connection stays in the backlog, so poll() would return at once and
        // the loop would spin. Back off for a bounded 100 ms, count the failure, log once per burst.
        if (options_.on_accept_error) {
          options_.on_accept_error(err, !in_burst);
        }
        in_burst = true;
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
      }
      continue;
    }
    in_burst = false;
    bool pend = false;
    {
      const std::lock_guard lock(pending_mutex_);
      if (pending_.size() < kMaxPending) {
        pending_.push_back(Pending{fd, Clock::now() + options_.triage_wait});
        pend = true;
      }
    }
    if (!pend) {
      enqueue_ordinary(fd);
    }
  }
}

Server::Lane Server::classify(int fd) {
  std::array<char, 16> buf{};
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
      return Lane::Probe;
    }
    if (seen.size() < probe.size() && probe.starts_with(seen)) {
      return Lane::Undecided;  // a prefix of a probe line: wait for the rest
    }
  }
  return Lane::Ordinary;
}

// The triage thread owns connections that have not shown their first bytes yet. It never blocks on one of them: it
// polls the whole set with a 10 ms timeout, so a silent connection costs nothing but a slot and the acceptor never
// waits.
void Server::triage_loop() {
  while (!stopping_.load()) {
    std::vector<Pending> batch;
    {
      const std::lock_guard lock(pending_mutex_);
      batch.swap(pending_);
    }
    if (batch.empty()) {
      poll(nullptr, 0, 5);
      continue;
    }
    std::vector<pollfd> fds;
    fds.reserve(batch.size());
    for (const Pending& pn : batch) {
      fds.push_back(pollfd{pn.fd, POLLIN, 0});
    }
    poll(fds.data(), fds.size(), 10);
    const auto now = Clock::now();
    std::vector<Pending> keep;
    for (std::size_t i = 0; i < batch.size(); ++i) {
      const int fd = batch[i].fd;
      Lane lane = Lane::Undecided;
      if (fds[i].revents != 0) {
        lane = classify(fd);
      }
      if (lane == Lane::Undecided && now >= batch[i].deadline) {
        lane = Lane::Ordinary;
      }
      if (lane == Lane::Probe) {
        enqueue_probe(fd);
      } else if (lane == Lane::Ordinary) {
        enqueue_ordinary(fd);
      } else {
        keep.push_back(batch[i]);
      }
    }
    if (!keep.empty()) {
      {
        const std::lock_guard lock(pending_mutex_);
        pending_.insert(pending_.end(), keep.begin(), keep.end());
      }
      poll(nullptr, 0, 2);  // a half-sent probe line is readable at once: do not spin on it
    }
  }
}

void Server::worker_loop(bool probe_lane) {
  std::deque<int>& queue = probe_lane ? probe_queue_ : queue_;
  std::condition_variable& cv = probe_lane ? probe_work_ : work_;
  const auto io = probe_lane ? std::min(options_.probe_deadline, options_.io_timeout) : options_.io_timeout;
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
    serve(fd, io);
    {
      const std::lock_guard lock(mutex_);
      active_.erase(fd);
    }
    close(fd);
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
  stopping_.store(true);
  work_.notify_all();
  probe_work_.notify_all();
  if (acceptor_.joinable()) {
    acceptor_.join();
  }
  if (triage_.joinable()) {
    triage_.join();
  }
  close(listen_fd_);
  {
    const std::lock_guard lock(pending_mutex_);
    for (const Pending& pn : pending_) {
      close(pn.fd);
    }
    pending_.clear();
  }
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
