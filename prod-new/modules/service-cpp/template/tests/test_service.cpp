#include "harness.hpp"
#include "orchestration/ledger_service.hpp"
#include "test_support.hpp"

using namespace service;
using orchestration::LedgerService;
using orchestration::ServiceError;
using support::dep;
using support::wd;

namespace {
struct Rig {
  support::RecordingTelemetry telemetry;
  shell::MemoryStore store;
  LedgerService service;
  explicit Rig(std::size_t window = 10) : service(store, telemetry, support::window(window)) {
    (void)service.recover({});
  }
};
}  // namespace

TEST(an_applied_command_is_journalled_counted_and_runs_in_its_span) {
  Rig rig;
  CHECK(*rig.service.apply(dep("a", 5)) == core::Outcome::Applied);
  CHECK(*rig.service.apply(wd("b", 2)) == core::Outcome::Applied);
  CHECK_EQ(*rig.service.balance(), 3);
  CHECK_EQ(rig.store.events()->size(), std::size_t{2});
  CHECK((rig.telemetry.spans == std::vector<std::string>{"svc.deposit", "svc.withdraw"}));
  CHECK(rig.telemetry.commands.back() == std::make_pair(std::string("withdraw"), std::string("applied")));
  CHECK_EQ(rig.telemetry.last_balance, 3);
}

TEST(a_duplicate_changes_nothing_and_is_not_journalled) {
  Rig rig;
  CHECK(*rig.service.apply(dep("a", 5)) == core::Outcome::Applied);
  CHECK(*rig.service.apply(dep("a", 5)) == core::Outcome::Duplicate);
  CHECK_EQ(*rig.service.balance(), 5);
  CHECK_EQ(rig.store.events()->size(), std::size_t{1});
}

TEST(a_rejected_or_invalid_command_is_reported_and_not_journalled) {
  Rig rig;
  CHECK(*rig.service.apply(wd("a", 1)) == core::Outcome::Rejected);
  CHECK(*rig.service.apply(dep("", 1)) == core::Outcome::Invalid);
  CHECK(rig.store.events()->empty());
}

TEST(an_unknown_kind_on_the_live_path_is_invalid_never_a_withdrawal) {
  Rig rig;
  CHECK(*rig.service.apply(dep("f", 50)) == core::Outcome::Applied);
  const auto r = rig.service.apply(core::Event{"x", static_cast<core::Kind>(5), 10});
  CHECK(r.has_value() && *r == core::Outcome::Invalid);
  CHECK_EQ(*rig.service.balance(), 50);
  CHECK_EQ(rig.store.events()->size(), std::size_t{1});
}

TEST(a_failing_journal_leaves_the_state_unchanged_and_is_counted_as_a_failed_command) {
  Rig rig;
  CHECK(*rig.service.apply(dep("a", 5)) == core::Outcome::Applied);
  rig.store.fail_next(1);
  CHECK(rig.service.apply(dep("b", 9)).error() == ServiceError::JournalFailed);
  CHECK_EQ(*rig.service.balance(), 5);
  CHECK(rig.telemetry.commands.back() == std::make_pair(std::string("deposit"), std::string("failed")));
  CHECK(*rig.service.apply(dep("b", 9)) == core::Outcome::Applied);  // the id was not remembered by the failed attempt
}

TEST(a_restarted_writer_over_the_same_journal_continues_where_the_crashed_one_stopped) {
  Rig first;
  CHECK(*first.service.apply(dep("a", 5)) == core::Outcome::Applied);
  CHECK(*first.service.apply(wd("b", 2)) == core::Outcome::Applied);
  support::RecordingTelemetry t2;
  LedgerService second(first.store, t2, support::window(10));
  CHECK(second.recover(*first.store.events()).has_value());
  CHECK_EQ(*second.balance(), 3);
  CHECK(*second.apply(dep("a", 5)) == core::Outcome::Duplicate);
}
