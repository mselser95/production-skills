#include "harness.hpp"
#include "shell/router.hpp"
#include "test_support.hpp"

using namespace service;

namespace {

struct FixedIds final : shell::IdSource {
  int n{0};
  std::string hex(std::size_t bytes) override {
    std::string s(bytes * 2, '0');
    s.back() = static_cast<char>('1' + (n++ % 9));
    return s;
  }
};

struct Rig {
  shell::Logger logger{nullptr};
  support::RecordingTelemetry unused;
  shell::MemoryStore store;
  FixedIds ids;
  shell::Metrics metrics{"test"};
  shell::Observability observability{metrics, ids};
  orchestration::LedgerService ledger{store, observability, support::window(10)};
  shell::Lifecycle lifecycle;
  shell::Router router{ledger, metrics, observability, logger, ids, lifecycle};

  shell::Response call(const std::string& method, const std::string& target, const std::string& traceparent = "") {
    shell::Request r;
    r.method = method;
    const auto q = target.find('?');
    r.path = target.substr(0, q);
    r.query = q == std::string::npos ? "" : target.substr(q + 1);
    r.traceparent = traceparent;
    return router.handle(r);
  }
};

}  // namespace

TEST(before_recovery_only_health_and_metrics_are_served) {
  Rig rig;
  CHECK_EQ(rig.call("GET", "/healthz").status, 200);
  CHECK_EQ(rig.call("GET", "/metrics").status, 200);
  CHECK_EQ(rig.call("GET", "/readyz").status, 503);
  CHECK_EQ(rig.call("GET", "/balance").status, 503);
  CHECK_EQ(rig.call("POST", "/deposit?id=a&amount=5").status, 503);
  CHECK_EQ(rig.call("POST", "/withdraw?id=a&amount=5").status, 503);
  CHECK(rig.store.events()->empty());
}

TEST(a_failed_recovery_keeps_readiness_false_and_serves_nothing) {
  Rig rig;
  CHECK(!rig.ledger.recover(std::vector<core::Event>{support::wd("a", 1)}).has_value());
  rig.lifecycle.recovery_failed = true;
  const auto r = rig.call("GET", "/readyz");
  CHECK_EQ(r.status, 503);
  CHECK_EQ(r.body, std::string("recovery failed\n"));
  CHECK_EQ(rig.call("GET", "/balance").status, 503);
  CHECK_EQ(rig.call("POST", "/deposit?id=a&amount=5").status, 503);
}

TEST(after_recovery_the_surface_serves_and_drain_drops_readiness_first) {
  Rig rig;
  CHECK(rig.ledger.recover({}).has_value());
  CHECK_EQ(rig.call("GET", "/readyz").status, 200);
  CHECK_EQ(rig.call("POST", "/deposit?id=a&amount=5").body, std::string("applied\n"));
  CHECK_EQ(rig.call("POST", "/deposit?id=a&amount=5").body, std::string("duplicate\n"));
  CHECK_EQ(rig.call("POST", "/withdraw?id=b&amount=9").status, 409);
  CHECK_EQ(rig.call("POST", "/withdraw?id=c&amount=2").status, 200);
  CHECK_EQ(rig.call("GET", "/balance").body, std::string("3\n"));
  rig.lifecycle.draining = true;
  CHECK_EQ(rig.call("GET", "/readyz").status, 503);
  CHECK_EQ(rig.call("GET", "/readyz").body, std::string("draining\n"));
  CHECK_EQ(rig.call("GET", "/healthz").status, 200);
}

TEST(bad_commands_are_400_and_never_reach_the_balance) {
  Rig rig;
  CHECK(rig.ledger.recover({}).has_value());
  for (const char* q : {"", "id=a", "amount=5", "id=a&amount=x", "id=a&amount=-5", "id=a&amount=0", "id=a&amount=5.5",
                        "id=a&amount=99999999999999999999", "id=a%20b&amount=5", "id=&amount=5", "id=a&id=b&amount=1",
                        "id=a&amount=1&amount=2", "=x"}) {
    CHECK_MSG(rig.call("POST", std::string("/deposit?") + q).status == 400, q);
  }
  CHECK_EQ(rig.call("GET", "/balance").body, std::string("0\n"));
}

TEST(methods_and_paths_are_closed) {
  Rig rig;
  CHECK(rig.ledger.recover({}).has_value());
  CHECK_EQ(rig.call("GET", "/deposit?id=a&amount=1").status, 405);
  CHECK_EQ(rig.call("POST", "/balance").status, 405);
  CHECK_EQ(rig.call("POST", "/healthz").status, 405);
  CHECK_EQ(rig.call("GET", "/nothing").status, 404);
  CHECK_EQ(rig.call("GET", "/").status, 404);
}

TEST(an_incoming_traceparent_is_continued_and_returned) {
  Rig rig;
  CHECK(rig.ledger.recover({}).has_value());
  const std::string tp = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";
  const auto r = rig.call("POST", "/deposit?id=a&amount=1", tp);
  CHECK(r.traceparent.substr(0, 36) == tp.substr(0, 36));     // same version and trace id
  CHECK(r.traceparent.substr(36, 16) != "00f067aa0ba902b7");  // a fresh span id
  CHECK(r.traceparent.substr(53) == "01");
  bool http = false;
  bool child = false;
  for (const auto& s : rig.observability.spans()) {
    if (s.name == "http POST /deposit") {
      http = s.trace_id == "4bf92f3577b34da6a3ce929d0e0e4736" && s.parent_id == "00f067aa0ba902b7";
    }
    if (s.name == "svc.deposit") {
      child = s.trace_id == "4bf92f3577b34da6a3ce929d0e0e4736" && s.parent_id == r.traceparent.substr(36, 16);
    }
  }
  CHECK(http);
  CHECK(child);
}

TEST(a_malformed_traceparent_starts_a_new_trace) {
  Rig rig;
  for (const char* tp : {"garbage", "00-00000000000000000000000000000000-00f067aa0ba902b7-01",
                         "00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01",
                         "00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01",
                         "01-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"}) {
    const auto r = rig.call("GET", "/healthz", tp);
    CHECK_MSG(r.traceparent.size() == 55 && r.traceparent.find("4bf92f35") == std::string::npos, tp);
  }
}

TEST(the_probe_only_surface_serves_the_two_probes_and_nothing_else) {
  Rig rig;
  CHECK(rig.ledger.recover({}).has_value());
  auto call = [&](const std::string& method, const std::string& path) {
    shell::Request r;
    r.method = method;
    r.path = path;
    return rig.router.handle_probe_only(r);
  };
  CHECK_EQ(call("GET", "/healthz").status, 200);
  CHECK_EQ(call("GET", "/readyz").status, 200);
  for (const char* p : {"/metrics", "/balance", "/deposit", "/withdraw", "/", "/healthz/x"}) {
    CHECK_MSG(call("GET", p).status == 404, p);
  }
  CHECK_EQ(call("POST", "/deposit").status, 404);
  CHECK_EQ(call("POST", "/healthz").status, 405);  // the router's own method rule still applies to the two probes
  CHECK_EQ(rig.store.events()->size(), std::size_t{0});
}
