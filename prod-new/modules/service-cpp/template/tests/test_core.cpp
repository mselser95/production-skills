#include <limits>

#include "core/ledger.hpp"
#include "harness.hpp"
#include "test_support.hpp"

using namespace service::core;
using support::dep;
using support::wd;

TEST(an_applied_deposit_and_withdrawal_move_the_balance) {
  auto l = Ledger::empty().decide(dep("a", 10), false);
  CHECK(l.has_value());
  CHECK_EQ(l->balance(), 10);
  auto w = l->decide(wd("b", 4), false);
  CHECK(w.has_value());
  CHECK_EQ(w->balance(), 6);
}

TEST(an_uncovered_withdrawal_is_rejected_and_leaves_the_ledger_alone) {
  const auto l = Ledger::empty().decide(dep("a", 5), false);
  const auto r = l->decide(wd("b", 6), false);
  CHECK(!r.has_value());
  CHECK(r.error() == DomainError::InsufficientFunds);
  CHECK_EQ(l->balance(), 5);
}

TEST(an_event_needs_a_bounded_non_empty_id_and_a_positive_amount) {
  const Ledger e = Ledger::empty();
  CHECK(e.decide(dep("", 1), false).error() == DomainError::InvalidEvent);
  CHECK(e.decide(dep(std::string(65, 'x'), 1), false).error() == DomainError::InvalidEvent);
  CHECK(e.decide(dep(std::string(64, 'x'), 1), false).has_value());
  CHECK(e.decide(dep("a", 0), false).error() == DomainError::InvalidEvent);
  CHECK(e.decide(dep("a", -3), false).error() == DomainError::InvalidEvent);
  CHECK(e.decide(dep("a b", 1), false).error() == DomainError::InvalidEvent);
  CHECK(e.decide(dep("a\n", 1), false).error() == DomainError::InvalidEvent);
}

TEST(a_seen_id_is_a_duplicate) {
  const auto r = Ledger::empty().decide(dep("a", 1), true);
  CHECK(r.error() == DomainError::AlreadySeen);
  CHECK(outcome_of(r.error()) == Outcome::Duplicate);
}

TEST(the_balance_is_capped_at_the_signed_64_bit_maximum) {
  const auto top = Ledger::empty().decide(dep("a", std::numeric_limits<std::int64_t>::max()), false);
  CHECK(top.has_value());
  const auto over = top->decide(dep("b", 1), false);
  CHECK(over.error() == DomainError::BalanceOverflow);
  CHECK(outcome_of(over.error()) == Outcome::Rejected);
}

TEST(an_unknown_kind_is_refused_never_treated_as_a_withdrawal) {
  // A value outside the enumeration, as a bad cast or a decoder bug could produce.
  const Event odd{"a", static_cast<Kind>(7), 1};
  const auto fresh = Ledger::empty().decide(odd, false);
  CHECK(fresh.error() == DomainError::UnknownKind);
  const auto funded = Ledger::empty().decide(dep("f", 100), false);
  const auto r = funded->decide(odd, false);
  CHECK(!r.has_value());
  CHECK(r.error() == DomainError::UnknownKind);
  CHECK(outcome_of(DomainError::UnknownKind) == Outcome::Invalid);
  CHECK(label(static_cast<Kind>(7)) == "unknown");
}

TEST(every_label_is_distinct_and_lowercase) {
  CHECK(label(Kind::Deposit) == "deposit");
  CHECK(label(Kind::Withdraw) == "withdraw");
  CHECK(label(Outcome::Applied) == "applied");
  CHECK(label(Outcome::Duplicate) == "duplicate");
  CHECK(label(Outcome::Rejected) == "rejected");
  CHECK(label(Outcome::Invalid) == "invalid");
  CHECK(label(DomainError::InsufficientFunds) == "insufficient_funds");
}
