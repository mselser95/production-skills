#include <random>

#include "harness.hpp"
#include "orchestration/journal.hpp"
#include "test_support.hpp"

using namespace service::orchestration;
using support::dep;
using support::wd;

TEST(a_well_formed_journal_decodes_in_order_and_round_trips) {
  const std::vector<service::core::Event> events{dep("a", 5), wd("b", 2), dep("a", 9)};
  std::string text;
  for (std::size_t i = 0; i < events.size(); ++i) {
    text += encode_record(i, events[i]);
  }
  const auto decoded = decode_journal(text);
  CHECK(decoded.has_value());
  CHECK(*decoded == events);
  CHECK(decode_journal("")->empty());
}

namespace {
void expect_fault(const std::string& text, std::size_t record, const char* needle) {
  const auto r = decode_journal(text);
  CHECK_MSG(!r.has_value(), text);
  if (!r) {
    CHECK_EQ(r.error().record, record);
    CHECK_MSG(r.error().reason.find(needle) != std::string::npos, r.error().reason);
    CHECK(r.error().reason.find("12345") == std::string::npos);  // never the offending text
  }
}
}  // namespace

TEST(a_duplicate_or_out_of_order_sequence_number_is_a_fault) {
  expect_fault("0 deposit a 1\n0 deposit b 1\n", 1, "repeats");
  expect_fault("0 deposit a 1\n1 deposit b 1\n1 deposit c 1\n", 2, "repeats");
  expect_fault("0 deposit a 1\n2 deposit b 1\n", 1, "skips");
  expect_fault("1 deposit a 1\n", 0, "skips");
}

TEST(a_malformed_record_is_a_fault) {
  expect_fault("0 deposit a 1", 0, "newline");
  expect_fault("0 deposit a\n", 0, "four fields");
  expect_fault("0 transfer a 1\n", 0, "kind");
  expect_fault("0 deposit a b12345\n", 0, "amount");
  expect_fault("0 deposit a 0\n", 0, "amount");
  expect_fault("0 deposit a -4\n", 0, "amount");
  expect_fault("0 deposit a 99999999999999999999\n", 0, "amount");
  expect_fault("0 deposit a +4\n", 0, "amount");
  expect_fault("0 deposit a 1 2\n", 0, "amount");
  expect_fault("00 deposit a 1\n", 0, "canonical");
  expect_fault("0 deposit a%20 1\n", 0, "id");
  expect_fault("0  deposit a 1\n", 0, "kind");
  expect_fault("0 deposit a 007\n", 0, "amount");
  expect_fault("0 deposit a 1\n\n", 1, "four fields");
  expect_fault(std::string("0 deposit ") + std::string(200, 'x') + " 1\n", 0, "line limit");
}

TEST(the_same_id_in_two_records_is_legal_it_left_the_window_between_them) {
  const auto r = decode_journal("0 deposit a 1\n1 deposit b 1\n2 deposit a 1\n");
  CHECK(r.has_value());
  CHECK_EQ(r->size(), std::size_t{3});
}

TEST(random_text_never_crashes_the_decoder_and_a_decode_is_re_encodable) {
  std::mt19937_64 rng(testing::seed());
  const std::string alphabet = "0123456789 \ndepositwithdraw-+a";
  for (int i = 0; i < 2000; ++i) {
    std::string s;
    const auto n = rng() % 80;
    for (std::size_t k = 0; k < n; ++k) {
      s.push_back(alphabet[rng() % alphabet.size()]);
    }
    const auto r = decode_journal(s);
    if (r) {
      std::string again;
      for (std::size_t k = 0; k < r->size(); ++k) {
        again += encode_record(k, (*r)[k]);
      }
      CHECK_MSG(again == s, "seed " + std::to_string(testing::seed()));
    }
  }
}
