#include "harness.hpp"
#include "shell/config.hpp"

using namespace service::shell;

TEST(the_defaults_are_loopback_8080_and_a_window_of_100000) {
  const auto c = config_from({});
  CHECK(c.has_value());
  CHECK_EQ(c->host, std::string("127.0.0.1"));
  CHECK_EQ(c->port, std::uint16_t{8080});
  CHECK_EQ(c->idempotency_window, std::size_t{100000});
  CHECK(c->journal_file.empty());
}

TEST(valid_values_are_read) {
  const auto c = config_from({{"SVC_HOST", "0.0.0.0"},
                              {"SVC_PORT", "0"},
                              {"SVC_IDEMPOTENCY_WINDOW", "1000000"},
                              {"SVC_DRAIN_MILLIS", "0"},
                              {"SVC_SHUTDOWN_MILLIS", "1000"},
                              {"SVC_WORKERS", "2"},
                              {"SVC_REVISION", "abc"},
                              {"SVC_JOURNAL_FILE", "/data/journal"}});
  CHECK(c.has_value());
  CHECK_EQ(c->idempotency_window, std::size_t{1000000});
  CHECK_EQ(c->revision, std::string("abc"));
}

TEST(a_bad_value_names_the_variable_and_never_echoes_the_value) {
  for (const auto& [key, value] :
       std::vector<std::pair<std::string, std::string>>{{"SVC_PORT", "70000"},
                                                        {"SVC_PORT", "x8y"},
                                                        {"SVC_PORT", ""},
                                                        {"SVC_PORT", "-1"},
                                                        {"SVC_PORT", "80 "},
                                                        {"SVC_IDEMPOTENCY_WINDOW", "0"},
                                                        {"SVC_IDEMPOTENCY_WINDOW", "1000001"},
                                                        {"SVC_WORKERS", "0"},
                                                        {"SVC_IO_TIMEOUT_MILLIS", "99"},
                                                        {"SVC_DRAIN_MILLIS", "999999999999999999999"},
                                                        {"SVC_HOST", "localhost"},
                                                        {"SVC_HOST", "999.1.1.1"},
                                                        {"SVC_JOURNAL_FILE", ""}}) {
    const auto c = config_from({{key, value}});
    CHECK_MSG(!c.has_value(), std::string(key).append("=").append(value));
    if (!c && !value.empty()) {
      CHECK_MSG(c.error().find(key) != std::string::npos, c.error());
      CHECK_MSG(c.error().find(value) == std::string::npos || value.size() < 3, c.error());
    }
  }
}

TEST(the_drain_is_shorter_than_the_shutdown) {
  CHECK(!config_from({{"SVC_DRAIN_MILLIS", "5000"}, {"SVC_SHUTDOWN_MILLIS", "5000"}}).has_value());
  CHECK(config_from({{"SVC_DRAIN_MILLIS", "4999"}, {"SVC_SHUTDOWN_MILLIS", "5000"}}).has_value());
}

TEST(the_optional_probe_listener_is_off_by_default_and_validated) {
  const auto off = config_from({});
  CHECK(off.has_value() && off->probe_port == 0);
  const auto on = config_from({{"SVC_PROBE_PORT", "9090"}, {"SVC_PROBE_HOST", "10.0.0.5"}});
  CHECK(on.has_value() && on->probe_port == 9090 && on->probe_host == "10.0.0.5");
  CHECK(!config_from({{"SVC_PROBE_PORT", "0"}}).has_value());
  CHECK(!config_from({{"SVC_PROBE_PORT", "99999"}}).has_value());
  CHECK(!config_from({{"SVC_PROBE_HOST", "localhost"}}).has_value());
  CHECK(!config_from({{"SVC_PORT", "9090"}, {"SVC_PROBE_PORT", "9090"}}).has_value());
}
