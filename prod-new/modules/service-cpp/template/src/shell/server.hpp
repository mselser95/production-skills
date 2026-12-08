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

  /// Stops accepting, lets in-flight requests finish for up to `grace`, then cuts the rest. Idempotent.
  void stop(std::chrono::milliseconds grace);

 private:
  Server(ServerOptions options, Handler handler, int listen_fd, std::uint16_t port);

  void accept_loop();
  void worker_loop();
  void serve(int fd);

  ServerOptions options_;
  Handler handler_;
  int listen_fd_;
  std::uint16_t port_;
  std::atomic<bool> stopping_{false};
  std::mutex mutex_;
  std::condition_variable work_;
  std::condition_variable idle_;
  std::deque<int> queue_;
  std::set<int> active_;
  std::thread acceptor_;
  std::vector<std::thread> workers_;
  bool stopped_{false};
};

}  // namespace service::shell
