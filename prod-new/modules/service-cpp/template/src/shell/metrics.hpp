// The Prometheus text exposition of the three series the service declares in observability/emitted-metrics.yaml.
#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <string>
#include <string_view>

namespace service::shell {

class Metrics {
 public:
  explicit Metrics(std::string revision) : revision_(std::move(revision)) {}

  /// Counts one command; a command or outcome outside the declared closed sets is ignored (no unbounded labels).
  void command(std::string_view command, std::string_view outcome) noexcept;
  /// Counts one failed accept that made the listener back off (descriptors or memory exhausted).
  void accept_error() noexcept { accept_errors_.fetch_add(1, std::memory_order_relaxed); }
  /// Connections in triage right now: read from the server's own counter at scrape time (attach once the server runs).
  void attach_triage(const std::atomic<std::size_t>* counter) noexcept { triage_.store(counter); }
  void balance(std::int64_t minor_units) noexcept { balance_.store(minor_units, std::memory_order_relaxed); }
  [[nodiscard]] std::string scrape() const;

  static constexpr std::array<std::string_view, 2> kCommands{"deposit", "withdraw"};
  static constexpr std::array<std::string_view, 5> kOutcomes{"applied", "duplicate", "rejected", "invalid", "failed"};

 private:
  std::string revision_;
  std::array<std::array<std::atomic<std::uint64_t>, kOutcomes.size()>, kCommands.size()> counts_{};
  std::atomic<std::int64_t> balance_{0};
  std::atomic<std::uint64_t> accept_errors_{0};
  std::atomic<const std::atomic<std::size_t>*> triage_{nullptr};
};

}  // namespace service::shell
