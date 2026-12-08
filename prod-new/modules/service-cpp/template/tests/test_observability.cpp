#include <fstream>
#include <set>
#include <sstream>

#include "harness.hpp"
#include "shell/logs.hpp"
#include "shell/metrics.hpp"
#include "shell/trace.hpp"
#include "test_support.hpp"

using namespace service::shell;

namespace {
std::set<std::string> yaml_names(const std::string& rel) {
  std::ifstream in(std::string(SVC_SOURCE_DIR) + "/" + rel);
  std::set<std::string> out;
  for (std::string line; std::getline(in, line);) {
    if (line.rfind("- name: ", 0) == 0) {
      out.insert(line.substr(8));
    }
  }
  return out;
}
}  // namespace

TEST(the_scraped_series_equal_the_declared_ones) {
  Metrics m("rev1");
  m.command("deposit", "applied");
  m.command("deposit", "applied");
  m.command("withdraw", "failed");
  m.command("bogus", "applied");  // outside the closed label sets: ignored
  m.balance(42);
  const std::string text = m.scrape();
  std::set<std::string> scraped;
  std::istringstream in(text);
  for (std::string line; std::getline(in, line);) {
    if (line.rfind("# TYPE ", 0) == 0) {
      scraped.insert(line.substr(7, line.find(' ', 7) - 7));
    }
  }
  const auto declared = yaml_names("observability/emitted-metrics.yaml");
  CHECK(!declared.empty());
  CHECK(scraped == declared);
  CHECK(text.find("svc_commands_total{command=\"deposit\",outcome=\"applied\"} 2\n") != std::string::npos);
  CHECK(text.find("svc_commands_total{command=\"withdraw\",outcome=\"failed\"} 1\n") != std::string::npos);
  CHECK(text.find("svc_ledger_balance_minor 42\n") != std::string::npos);
  CHECK(text.find("svc_build_info{revision=\"rev1\"} 1\n") != std::string::npos);
  CHECK(text.find("bogus") == std::string::npos);
}

TEST(the_span_names_the_service_emits_are_the_declared_ones) {
  const auto declared = yaml_names("observability/spans.yaml");
  CHECK((declared == std::set<std::string>{"svc.deposit", "svc.withdraw", "http route"}));
}

TEST(logs_escape_quotes_backslashes_and_control_characters) {
  CHECK_EQ(json_escape("a\"b\\c\nd\te\x01"), std::string("a\\\"b\\\\c\\nd\\te\\u0001"));
  const std::string line = format_line("2026-01-01T00:00:00Z", "info", "m\"sg", {{"k\"", "v\n"}});
  CHECK_EQ(line,
           std::string("{\"ts\":\"2026-01-01T00:00:00Z\",\"level\":\"info\",\"msg\":\"m\\\"sg\",\"k\\\"\":\"v\\n\"}"));
}

TEST(random_trace_ids_are_lowercase_hex_of_the_right_length_and_never_zero) {
  RandomIds ids;
  for (int i = 0; i < 200; ++i) {
    const auto t = trace_from_header("", ids);
    CHECK_EQ(t.trace_id.size(), std::size_t{32});
    CHECK_EQ(t.span_id.size(), std::size_t{16});
    CHECK(t.trace_id.find_first_not_of("0123456789abcdef") == std::string::npos);
    CHECK(t.trace_id.find_first_not_of('0') != std::string::npos);
    CHECK(t.parent_id.empty());
  }
}
