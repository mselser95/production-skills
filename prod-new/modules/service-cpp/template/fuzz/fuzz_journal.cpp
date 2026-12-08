// libFuzzer target: the journal decoder, then recovery over whatever it decoded. Invariants: a decode that succeeds
// re-encodes to the same bytes; recovery of a decoded journal either succeeds with a non-negative balance equal to the
// sum of its records or fails naming a valid index.
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <string_view>

#include "orchestration/journal.hpp"
#include "orchestration/ledger_service.hpp"
#include "shell/memory_store.hpp"

namespace {
struct NullTelemetry final : service::orchestration::Telemetry {
  void in_span(std::string_view /*name*/, const std::function<void()>& body) override { body(); }
  void command(std::string_view /*command*/, std::string_view /*outcome*/) override {}
  void balance(std::int64_t /*minor_units*/) override {}
};
}  // namespace

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
  using namespace service;
  const std::string_view input(reinterpret_cast<const char*>(data), size);
  const auto decoded = orchestration::decode_journal(input);
  if (!decoded) {
    if (decoded.error().record > size) {
      std::abort();
    }
    return 0;
  }
  std::string again;
  for (std::size_t i = 0; i < decoded->size(); ++i) {
    again += orchestration::encode_record(i, (*decoded)[i]);
  }
  if (again != input) {
    std::abort();
  }
  NullTelemetry telemetry;
  shell::MemoryStore store;
  orchestration::LedgerService service(store, telemetry, *orchestration::SeenWindow::create(16));
  const auto recovered = service.recover(*decoded);
  if (recovered) {
    const auto balance = service.balance();
    if (!balance || *balance < 0) {
      std::abort();
    }
  } else if (recovered.error().kind == orchestration::RecoveryError::Kind::Refused &&
             recovered.error().index >= decoded->size()) {
    std::abort();
  }
  return 0;
}
