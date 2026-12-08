// Port: what the writer reports. Nothing a reporter does can change the ledger: the state moves only after the journal
// accepted the event, and only the core decides it.
#pragma once

#include <cstdint>
#include <functional>
#include <string_view>

namespace service::orchestration {

class Telemetry {
 public:
  Telemetry() = default;
  Telemetry(const Telemetry&) = delete;
  Telemetry& operator=(const Telemetry&) = delete;
  Telemetry(Telemetry&&) = delete;
  Telemetry& operator=(Telemetry&&) = delete;
  virtual ~Telemetry() = default;

  /// Runs `body` inside a span called `name` (svc.deposit, svc.withdraw).
  virtual void in_span(std::string_view name, const std::function<void()>& body) = 0;
  /// Counts one command by command (deposit, withdraw) and outcome (applied, duplicate, rejected, invalid, failed).
  virtual void command(std::string_view command, std::string_view outcome) = 0;
  /// The balance after the last change.
  virtual void balance(std::int64_t minor_units) = 0;
};

}  // namespace service::orchestration
