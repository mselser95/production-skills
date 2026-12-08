// The recovery rules, one test each. Every rule has a red control in the module's selftest (a mutation that breaks it).
#include "harness.hpp"
#include "orchestration/ledger_service.hpp"
#include "test_support.hpp"

using namespace service;
using orchestration::LedgerService;
using orchestration::RecoveryError;
using orchestration::ServiceError;
using support::dep;
using support::wd;

namespace {

struct Rig {
  support::RecordingTelemetry telemetry;
  shell::MemoryStore store;
  LedgerService service;
  explicit Rig(std::size_t window) : service(store, telemetry, support::window(window)) {}
};

core::Outcome outcome(const std::expected<core::Outcome, ServiceError>& r) {
  return *r;
}

}  // namespace

TEST(a_journal_entry_the_core_refuses_fails_recovery_naming_index_and_id_never_an_amount) {
  Rig rig(10);
  const std::vector<core::Event> journal{dep("a", 5), wd("overdraw", 987654321), dep("c", 1)};
  const auto r = rig.service.recover(journal);
  CHECK(!r.has_value());
  CHECK(r.error().kind == RecoveryError::Kind::Refused);
  CHECK_EQ(r.error().index, std::size_t{1});
  CHECK_EQ(r.error().id, std::string("overdraw"));
  const std::string message = r.error().message();
  CHECK(message.find("entry 1") != std::string::npos);
  CHECK(message.find("overdraw") != std::string::npos);
  CHECK(message.find("987654321") == std::string::npos);
  CHECK(message.find("insufficient_funds") != std::string::npos);
}

TEST(an_invalid_journal_entry_is_refused_on_replay) {
  Rig rig(10);
  const auto r = rig.service.recover(std::vector<core::Event>{dep("a", 1), dep("b", 0)});
  CHECK(!r.has_value());
  CHECK_EQ(r.error().index, std::size_t{1});
  CHECK(r.error().reason == core::DomainError::InvalidEvent);
}

TEST(an_unknown_event_kind_in_the_journal_is_refused_on_replay) {
  Rig rig(10);
  const auto r =
      rig.service.recover(std::vector<core::Event>{dep("a", 9), core::Event{"x", static_cast<core::Kind>(9), 1}});
  CHECK(!r.has_value());
  CHECK(r.error().reason == core::DomainError::UnknownKind);
  CHECK_EQ(r.error().index, std::size_t{1});
}

TEST(a_failed_recovery_serves_nothing_and_readiness_stays_false) {
  Rig rig(10);
  CHECK(!rig.service.recover(std::vector<core::Event>{wd("a", 1)}).has_value());
  CHECK(!rig.service.recovered());
  CHECK(rig.service.apply(dep("b", 1)).error() == ServiceError::NotRecovered);
  CHECK(rig.service.balance().error() == ServiceError::NotRecovered);
  CHECK(rig.store.events()->empty());
}

TEST(nothing_is_served_before_recovery_has_succeeded) {
  Rig rig(10);
  CHECK(!rig.service.recovered());
  CHECK(rig.service.apply(dep("a", 1)).error() == ServiceError::NotRecovered);
  CHECK(rig.service.balance().error() == ServiceError::NotRecovered);
  CHECK(rig.store.events()->empty());
  CHECK(rig.telemetry.spans.empty());
  CHECK(rig.service.recover({}).has_value());
  CHECK(rig.service.recovered());
  CHECK(outcome(rig.service.apply(dep("a", 1))) == core::Outcome::Applied);
}

TEST(replay_applies_every_entry_regardless_of_the_window) {
  Rig rig(2);  // the window holds 2 ids; the journal holds 5
  const std::vector<core::Event> journal{dep("a", 1), dep("b", 2), dep("c", 3), dep("d", 4), dep("e", 5)};
  CHECK(rig.service.recover(journal).has_value());
  CHECK_EQ(*rig.service.balance(), 15);
  CHECK((rig.service.window_members() == std::vector<std::string>{"d", "e"}));
}

TEST(a_re_seen_id_sits_at_its_last_occurrence_in_the_rebuilt_window) {
  // Live window of 1: [a, b, a] is a legal journal (each id left the window before it came back).
  Rig live(1);
  CHECK(live.service.recover({}).has_value());
  CHECK(outcome(live.service.apply(dep("a", 1))) == core::Outcome::Applied);
  CHECK(outcome(live.service.apply(dep("b", 1))) == core::Outcome::Applied);
  CHECK(outcome(live.service.apply(dep("a", 1))) == core::Outcome::Applied);
  const auto journal = *live.store.events();
  CHECK_EQ(journal.size(), std::size_t{3});

  Rig rig(3);
  CHECK(rig.service.recover(journal).has_value());
  CHECK((rig.service.window_members() == std::vector<std::string>{"b", "a"}));
  CHECK(outcome(rig.service.apply(dep("c", 1))) == core::Outcome::Applied);
  CHECK(outcome(rig.service.apply(dep("d", 1))) == core::Outcome::Applied);  // b leaves, a stays (its LAST position)
  CHECK(outcome(rig.service.apply(dep("a", 1))) == core::Outcome::Duplicate);
  CHECK(outcome(rig.service.apply(dep("b", 1))) == core::Outcome::Applied);
}

TEST(recovery_runs_once) {
  Rig rig(10);
  CHECK(rig.service.recover({}).has_value());
  const auto again = rig.service.recover({});
  CHECK(!again.has_value());
  CHECK(again.error().kind == RecoveryError::Kind::NotFresh);
}

TEST(recovery_after_a_command_is_refused_and_changes_nothing) {
  Rig rig(10);
  CHECK(rig.service.recover({}).has_value());
  CHECK(outcome(rig.service.apply(dep("a", 7))) == core::Outcome::Applied);
  const auto again = rig.service.recover(std::vector<core::Event>{dep("zzz", 1)});
  CHECK(again.error().kind == RecoveryError::Kind::NotFresh);
  CHECK_EQ(*rig.service.balance(), 7);
}

TEST(recovery_after_a_failed_command_is_refused) {
  Rig rig(10);
  CHECK(rig.service.recover({}).has_value());
  rig.store.fail_next(1);
  CHECK(rig.service.apply(dep("a", 7)).error() == ServiceError::JournalFailed);
  CHECK(rig.service.recover({}).error().kind == RecoveryError::Kind::NotFresh);
}

TEST(a_second_recovery_after_a_failed_one_is_refused) {
  Rig rig(10);
  CHECK(!rig.service.recover(std::vector<core::Event>{wd("a", 1)}).has_value());
  CHECK(rig.service.recover({}).error().kind == RecoveryError::Kind::NotFresh);
  CHECK(!rig.service.recovered());
}

TEST(a_journal_that_could_not_be_decoded_spends_the_recovery) {
  Rig rig(10);
  rig.service.fail_recovery();
  CHECK(!rig.service.recovered());
  CHECK(rig.service.recover({}).error().kind == RecoveryError::Kind::NotFresh);
  CHECK(rig.service.apply(dep("a", 1)).error() == ServiceError::NotRecovered);
}

TEST(recovery_publishes_the_balance_once_on_success_and_never_on_failure) {
  Rig ok(10);
  CHECK(ok.service.recover(std::vector<core::Event>{dep("a", 4), dep("b", 6)}).has_value());
  CHECK_EQ(ok.telemetry.balances, 1);
  CHECK_EQ(ok.telemetry.last_balance, 10);
  Rig bad(10);
  CHECK(!bad.service.recover(std::vector<core::Event>{dep("a", 4), wd("b", 6)}).has_value());
  CHECK_EQ(bad.telemetry.balances, 0);
}
