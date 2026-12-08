// Property-style tests: randomized with a FIXED seed (TEST_SEED overrides it), printed with every failure.
#include <random>
#include <set>

#include "core/ledger.hpp"
#include "harness.hpp"
#include "orchestration/ledger_service.hpp"
#include "test_support.hpp"

using namespace service;
using support::dep;
using support::wd;

namespace {

core::Event random_event(std::mt19937_64& rng, std::size_t id_space) {
  const auto id = "id" + std::to_string(rng() % id_space);
  const auto amount = static_cast<std::int64_t>(rng() % 50) - 5;  // some non-positive amounts
  return rng() % 2 == 0 ? dep(id, amount) : wd(id, amount);
}

}  // namespace

TEST(any_sequence_conserves_the_sum_of_the_applied_events_and_never_goes_negative) {
  std::mt19937_64 rng(testing::seed());
  for (int round = 0; round < 200; ++round) {
    core::Ledger ledger = core::Ledger::empty();
    std::set<std::string> seen;
    std::int64_t expected = 0;
    for (int i = 0; i < 100; ++i) {
      const core::Event e = random_event(rng, 20);
      const auto next = ledger.decide(e, seen.contains(e.id));
      if (next) {
        expected += e.kind == core::Kind::Deposit ? e.amount : -e.amount;
        seen.insert(e.id);
        ledger = *next;
      }
      CHECK_MSG(ledger.balance() >= 0 && ledger.balance() == expected, "seed " + std::to_string(testing::seed()));
    }
  }
}

TEST(re_applying_an_admitted_event_changes_nothing) {
  std::mt19937_64 rng(testing::seed());
  for (int i = 0; i < 500; ++i) {
    core::Ledger ledger = *core::Ledger::empty().decide(dep("seed", 1000), false);
    const core::Event e = random_event(rng, 5);
    const auto again = ledger.decide(e, true);
    CHECK_MSG(!again.has_value() && ledger.balance() == 1000, "seed " + std::to_string(testing::seed()));
  }
}

TEST(the_window_rebuilt_by_recovery_equals_the_live_window) {
  std::mt19937_64 rng(testing::seed());
  for (int round = 0; round < 100; ++round) {
    const std::size_t cap = 1 + (rng() % 8);
    support::RecordingTelemetry telemetry;
    shell::MemoryStore store;
    orchestration::LedgerService live(store, telemetry, support::window(cap));
    CHECK(live.recover({}).has_value());
    for (int i = 0; i < 60; ++i) {
      (void)live.apply(random_event(rng, 12));
    }
    const auto journal = *store.events();
    support::RecordingTelemetry telemetry2;
    shell::MemoryStore store2;
    orchestration::LedgerService rebuilt(store2, telemetry2, support::window(cap));
    CHECK(rebuilt.recover(journal).has_value());
    CHECK_MSG(rebuilt.window_members() == live.window_members(), "seed " + std::to_string(testing::seed()));
    CHECK_MSG(*rebuilt.balance() == *live.balance(), "seed " + std::to_string(testing::seed()));
  }
}
