// W3C trace context (the `traceparent` header). An incoming valid header is continued: same trace id, a fresh span id
// whose parent is the caller's span. A missing or malformed header starts a new trace. Nothing is exported from here:
// the ids ride on spans, in logs and in the response header.
#pragma once

#include <cstddef>
#include <mutex>
#include <random>
#include <string>
#include <string_view>

namespace service::shell {

struct Trace {
  std::string trace_id;
  std::string span_id;
  std::string parent_id;  // empty for a root span
  std::string flags{"01"};
};

class IdSource {
 public:
  IdSource() = default;
  IdSource(const IdSource&) = delete;
  IdSource& operator=(const IdSource&) = delete;
  IdSource(IdSource&&) = delete;
  IdSource& operator=(IdSource&&) = delete;
  virtual ~IdSource() = default;
  /// `bytes` random bytes as lowercase hex, never all zero.
  [[nodiscard]] virtual std::string hex(std::size_t bytes) = 0;
};

/// The production source: std::random_device seeds a generator; one lock.
class RandomIds final : public IdSource {
 public:
  RandomIds();
  [[nodiscard]] std::string hex(std::size_t bytes) override;

 private:
  std::mutex mutex_;
  std::mt19937_64 gen_;
};

/// `header` empty means absent.
[[nodiscard]] Trace trace_from_header(std::string_view header, IdSource& ids);
[[nodiscard]] std::string to_header(const Trace& trace);

}  // namespace service::shell
