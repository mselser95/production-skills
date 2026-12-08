// The ONLY place the process environment is read (`from_environment`, the single getenv call site of the service).
// A bad value names the variable and never echoes the rejected value.
#pragma once

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <expected>
#include <map>
#include <string>

namespace service::shell {

struct Config {
  std::string host{"127.0.0.1"};
  std::uint16_t port{8080};
  std::string revision{"dev"};
  std::chrono::milliseconds drain{2000};
  std::chrono::milliseconds shutdown{10000};
  std::size_t idempotency_window{100000};
  std::chrono::milliseconds io_timeout{5000};
  std::size_t workers{4};
  std::string journal_file;  // empty: start with an empty journal
  // Optional second listener that serves ONLY /healthz and /readyz, for an address the untrusted clients cannot reach.
  // SVC_PROBE_PORT unset (0) = off; SVC_PROBE_HOST defaults to 127.0.0.1.
  std::uint16_t probe_port{0};
  std::string probe_host{"127.0.0.1"};
};

using Env = std::map<std::string, std::string, std::less<>>;

/// Validates `env` (a snapshot). The error names the variable, never the value.
[[nodiscard]] std::expected<Config, std::string> config_from(const Env& env);

/// Reads the real process environment (the one getenv site) and validates it.
[[nodiscard]] std::expected<Config, std::string> config_from_environment();

}  // namespace service::shell
