#include "shell/config.hpp"

#include <arpa/inet.h>

#include <charconv>
#include <cstdlib>
#include <string_view>

namespace service::shell {
namespace {

constexpr std::size_t kMaxJournalPath = 4096;

std::expected<std::int64_t, std::string> int_in(const Env& env, std::string_view key, std::int64_t fallback,
                                                std::int64_t lo, std::int64_t hi) {
  const auto it = env.find(key);
  if (it == env.end()) {
    return fallback;
  }
  const std::string& raw = it->second;
  std::int64_t value = 0;
  const auto [ptr, ec] = std::from_chars(raw.data(), raw.data() + raw.size(), value);
  if (raw.empty() || ec != std::errc{} || ptr != raw.data() + raw.size() || value < lo || value > hi) {
    return std::unexpected(std::string(key) + " must be an integer in [" + std::to_string(lo) + ", " +
                           std::to_string(hi) + "]");
  }
  return value;
}

}  // namespace

std::expected<Config, std::string> config_from(const Env& env) {
  Config cfg;
  if (const auto it = env.find("SVC_HOST"); it != env.end()) {
    in_addr probe{};
    if (inet_pton(AF_INET, it->second.c_str(), &probe) != 1) {
      return std::unexpected(std::string("SVC_HOST must be an IPv4 address"));
    }
    cfg.host = it->second;
  }
  const auto port = int_in(env, "SVC_PORT", 8080, 0, 65535);
  if (!port) {
    return std::unexpected(port.error());
  }
  cfg.port = static_cast<std::uint16_t>(*port);
  if (const auto it = env.find("SVC_REVISION"); it != env.end()) {
    cfg.revision = it->second;
  }
  const auto drain = int_in(env, "SVC_DRAIN_MILLIS", 2000, 0, 60000);
  const auto shutdown = int_in(env, "SVC_SHUTDOWN_MILLIS", 10000, 1000, 120000);
  const auto window = int_in(env, "SVC_IDEMPOTENCY_WINDOW", 100000, 1, 1000000);
  const auto io = int_in(env, "SVC_IO_TIMEOUT_MILLIS", 5000, 100, 60000);
  const auto workers = int_in(env, "SVC_WORKERS", 4, 1, 64);
  for (const auto* r : {&drain, &shutdown, &window, &io, &workers}) {
    if (!*r) {
      return std::unexpected(r->error());
    }
  }
  if (*drain >= *shutdown) {
    return std::unexpected(std::string("SVC_DRAIN_MILLIS must be shorter than SVC_SHUTDOWN_MILLIS"));
  }
  cfg.drain = std::chrono::milliseconds(*drain);
  cfg.shutdown = std::chrono::milliseconds(*shutdown);
  cfg.idempotency_window = static_cast<std::size_t>(*window);
  cfg.io_timeout = std::chrono::milliseconds(*io);
  cfg.workers = static_cast<std::size_t>(*workers);
  if (const auto it = env.find("SVC_JOURNAL_FILE"); it != env.end()) {
    if (it->second.empty() || it->second.size() > kMaxJournalPath) {
      return std::unexpected(std::string("SVC_JOURNAL_FILE must be a non-empty path of at most 4096 bytes"));
    }
    cfg.journal_file = it->second;
  }
  if (const auto it = env.find("SVC_PROBE_HOST"); it != env.end()) {
    in_addr probe{};
    if (inet_pton(AF_INET, it->second.c_str(), &probe) != 1) {
      return std::unexpected(std::string("SVC_PROBE_HOST must be an IPv4 address"));
    }
    cfg.probe_host = it->second;
  }
  const auto probe_port = int_in(env, "SVC_PROBE_PORT", 0, 1, 65535);
  if (!probe_port) {
    return std::unexpected(probe_port.error());
  }
  cfg.probe_port = static_cast<std::uint16_t>(*probe_port);
  if (cfg.probe_port != 0 && cfg.probe_port == cfg.port) {
    return std::unexpected(std::string("SVC_PROBE_PORT must differ from SVC_PORT"));
  }
  return cfg;
}

std::expected<Config, std::string> config_from_environment() {
  Env env;
  for (const char* key :
       {"SVC_HOST", "SVC_PORT", "SVC_REVISION", "SVC_DRAIN_MILLIS", "SVC_SHUTDOWN_MILLIS", "SVC_IDEMPOTENCY_WINDOW",
        "SVC_IO_TIMEOUT_MILLIS", "SVC_WORKERS", "SVC_JOURNAL_FILE", "SVC_PROBE_HOST", "SVC_PROBE_PORT"}) {
    // The one getenv of the service, called once at boot before any thread exists.
    if (const char* value = std::getenv(key); value != nullptr) {  // NOLINT(concurrency-mt-unsafe)
      env.emplace(key, value);
    }
  }
  return config_from(env);
}

}  // namespace service::shell
