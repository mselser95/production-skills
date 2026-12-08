// Fakes shared by the tests: a recording Telemetry and ready-made events.
#pragma once

#include <string>
#include <utility>
#include <vector>

#include "core/event.hpp"
#include "orchestration/ledger_service.hpp"
#include "orchestration/seen_window.hpp"
#include "orchestration/telemetry.hpp"
#include "shell/memory_store.hpp"

namespace support {

inline service::core::Event dep(std::string id, std::int64_t amount) {
  return service::core::Event{std::move(id), service::core::Kind::Deposit, amount};
}
inline service::core::Event wd(std::string id, std::int64_t amount) {
  return service::core::Event{std::move(id), service::core::Kind::Withdraw, amount};
}

struct RecordingTelemetry final : service::orchestration::Telemetry {
  std::vector<std::string> spans;
  std::vector<std::pair<std::string, std::string>> commands;
  std::int64_t last_balance{-1};
  int balances{0};
  void in_span(std::string_view name, const std::function<void()>& body) override {
    spans.emplace_back(name);
    body();
  }
  void command(std::string_view c, std::string_view o) override {
    commands.emplace_back(std::string(c), std::string(o));
  }
  void balance(std::int64_t v) override {
    last_balance = v;
    ++balances;
  }
};

inline service::orchestration::SeenWindow window(std::size_t n) {
  return *service::orchestration::SeenWindow::create(n);
}

}  // namespace support
