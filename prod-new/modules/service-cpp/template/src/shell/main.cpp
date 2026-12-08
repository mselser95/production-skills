// The composition root: config, logger, journal, ledger, router, server; recovery; shutdown on SIGTERM / SIGINT.
// Order matters: the listener starts BEFORE recovery and answers 503 on everything but /healthz and /metrics until the
// ledger has recovered (readiness is false until then and after a failed recovery); then SIGTERM drops readiness
// first, waits `drain`, stops accepting, lets in-flight requests finish for the rest of `shutdown`, and exits 0.
#include <pthread.h>

#include <chrono>
#include <csignal>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <thread>

#include "orchestration/journal.hpp"
#include "orchestration/ledger_service.hpp"
#include "shell/config.hpp"
#include "shell/logs.hpp"
#include "shell/memory_store.hpp"
#include "shell/metrics.hpp"
#include "shell/observability.hpp"
#include "shell/router.hpp"
#include "shell/server.hpp"

namespace {

using namespace service;  // NOLINT(google-build-using-namespace)

constexpr std::size_t kMaxJournalBytes = std::size_t{64} * 1024 * 1024;

// The journal file (if any) is read and decoded here, in the shell; a fault is a recovery fault, not a crash.
std::expected<std::vector<core::Event>, orchestration::RecoveryError> load_journal(const std::string& path) {
  if (path.empty()) {
    return std::vector<core::Event>{};
  }
  std::ifstream in(path, std::ios::binary);
  if (!in) {
    return std::unexpected(orchestration::RecoveryError::unavailable("the journal file cannot be opened"));
  }
  const std::string text(std::istreambuf_iterator<char>(in), {});
  if (text.size() > kMaxJournalBytes) {
    return std::unexpected(orchestration::RecoveryError::unavailable("the journal file is over the size limit"));
  }
  auto events = orchestration::decode_journal(text);
  if (!events) {
    return std::unexpected(orchestration::RecoveryError::malformed(events.error().record, events.error().reason));
  }
  return *std::move(events);
}

}  // namespace

int main() {
  shell::Logger logger(stderr);
  const auto config = shell::config_from_environment();
  if (!config) {
    logger.error("invalid configuration", {{"error", config.error()}});
    return 2;
  }
  auto window = orchestration::SeenWindow::create(config->idempotency_window);
  if (!window) {
    logger.error("invalid configuration", {{"error", "SVC_IDEMPOTENCY_WINDOW is out of range"}});
    return 2;
  }

  sigset_t signals;
  sigemptyset(&signals);
  sigaddset(&signals, SIGTERM);
  sigaddset(&signals, SIGINT);
  pthread_sigmask(SIG_BLOCK, &signals, nullptr);  // before any thread exists: every thread inherits the mask

  shell::RandomIds ids;
  shell::Metrics metrics(config->revision);
  shell::Observability observability(metrics, ids);
  shell::MemoryStore store;
  orchestration::LedgerService ledger(store, observability, std::move(*window));
  shell::Lifecycle lifecycle;
  shell::Router router(ledger, metrics, observability, logger, ids, lifecycle);

  shell::ServerOptions options;
  options.host = config->host;
  options.port = config->port;
  options.workers = config->workers;
  options.io_timeout = config->io_timeout;
  options.on_accept_error = [&metrics, &logger](int err, bool first_of_burst) {
    metrics.accept_error();
    if (first_of_burst) {
      logger.error("accept is failing, backing off", {{"errno", std::to_string(err)}});
    }
  };
  auto server = shell::Server::start(options, [&router](const shell::Request& r) { return router.handle(r); });
  if (!server) {
    logger.error("cannot start the listener", {{"error", server.error()}});
    return 1;
  }
  metrics.attach_triage(&(*server)->triage_counter());
  logger.info("listening", {{"port", std::to_string((*server)->port())}});
  std::unique_ptr<shell::Server> probe_server;
  if (config->probe_port != 0) {
    shell::ServerOptions probe_options;
    probe_options.host = config->probe_host;
    probe_options.port = config->probe_port;
    probe_options.workers = 1;
    probe_options.queue_limit = 16;
    probe_options.io_timeout = config->io_timeout;
    auto started =
        shell::Server::start(probe_options, [&router](const shell::Request& r) { return router.handle_probe_only(r); });
    if (!started) {
      logger.error("cannot start the probe listener", {{"error", started.error()}});
      return 1;
    }
    probe_server = std::move(*started);
    logger.info("probe listener", {{"port", std::to_string(probe_server->port())}});
  }

  // Recovery runs with the listener already up: every route but /healthz and /metrics answers 503 until it succeeds.
  auto journal = load_journal(config->journal_file);
  std::expected<void, orchestration::RecoveryError> recovered{};
  if (journal) {
    bool seeded = true;
    for (const core::Event& e : *journal) {
      seeded = seeded && store.append(e).has_value();  // the in-memory journal holds the replayed history
    }
    recovered = seeded ? ledger.recover(*journal)
                       : std::unexpected(orchestration::RecoveryError::unavailable("the journal could not be seeded"));
    if (!seeded) {
      ledger.fail_recovery();
    }
  } else {
    recovered = std::unexpected(journal.error());
    ledger.fail_recovery();
  }
  if (recovered) {
    logger.info("recovered", {{"entries", std::to_string(journal->size())}});
  } else {
    lifecycle.recovery_failed.store(true);
    logger.error("recovery failed", {{"error", recovered.error().message()}});
  }

  int received = 0;
  sigwait(&signals, &received);
  logger.info("shutting down", {{"signal", std::to_string(received)}});
  lifecycle.draining.store(true);  // readiness drops first
  std::this_thread::sleep_for(config->drain);
  (*server)->stop(config->shutdown - config->drain);
  if (probe_server) {
    probe_server->stop(std::chrono::milliseconds(0));
  }
  logger.info("stopped");
  return 0;
}
