#include "shell/metrics.hpp"

#include <algorithm>

#include "shell/logs.hpp"

namespace service::shell {

void Metrics::command(std::string_view command, std::string_view outcome) noexcept {
  const auto* const c = std::ranges::find(kCommands, command);
  const auto* const o = std::ranges::find(kOutcomes, outcome);
  if (c == kCommands.end() || o == kOutcomes.end()) {
    return;
  }
  counts_[static_cast<std::size_t>(c - kCommands.begin())][static_cast<std::size_t>(o - kOutcomes.begin())].fetch_add(
      1, std::memory_order_relaxed);
}

std::string Metrics::scrape() const {
  std::string out;
  out += "# HELP svc_build_info Build information; the value is always 1.\n# TYPE svc_build_info gauge\n";
  out += "svc_build_info{revision=\"" + json_escape(revision_) + "\"} 1\n";
  out += "# HELP svc_commands_total Ledger commands by command and outcome.\n# TYPE svc_commands_total counter\n";
  for (std::size_t c = 0; c < kCommands.size(); ++c) {
    for (std::size_t o = 0; o < kOutcomes.size(); ++o) {
      out += "svc_commands_total{command=\"" + std::string(kCommands[c]) + "\",outcome=\"" + std::string(kOutcomes[o]) +
             "\"} " + std::to_string(counts_[c][o].load(std::memory_order_relaxed)) + "\n";
    }
  }
  out +=
      "# HELP svc_accept_errors_total Failed accepts the listener backed off from (descriptors or memory exhausted).\n";
  out += "# TYPE svc_accept_errors_total counter\n";
  out += "svc_accept_errors_total " + std::to_string(accept_errors_.load(std::memory_order_relaxed)) + "\n";
  const std::atomic<std::size_t>* triage = triage_.load();
  out += "# HELP svc_triage_pending Connections waiting in the listener's triage for their first bytes.\n";
  out += "# TYPE svc_triage_pending gauge\n";
  out += "svc_triage_pending " + std::to_string(triage != nullptr ? triage->load() : 0) + "\n";
  out += "# HELP svc_ledger_balance_minor Balance in minor units after the last applied command.\n";
  out += "# TYPE svc_ledger_balance_minor gauge\n";
  out += "svc_ledger_balance_minor " + std::to_string(balance_.load(std::memory_order_relaxed)) + "\n";
  return out;
}

}  // namespace service::shell
