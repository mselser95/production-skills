// Structured logs: one JSON object per line. Quotes, backslashes and control characters in every value are escaped.
#pragma once

#include <cstdio>
#include <mutex>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace service::shell {

using Fields = std::vector<std::pair<std::string, std::string>>;

/// `s` as the body of a JSON string (no surrounding quotes).
[[nodiscard]] std::string json_escape(std::string_view s);

/// One log line without the trailing newline; `ts` is supplied so the function is deterministic.
[[nodiscard]] std::string format_line(std::string_view ts, std::string_view level, std::string_view msg,
                                      const Fields& fields);

class Logger {
 public:
  explicit Logger(std::FILE* out) : out_(out) {}
  void info(std::string_view msg, const Fields& fields = {});
  void error(std::string_view msg, const Fields& fields = {});

 private:
  void write(std::string_view level, std::string_view msg, const Fields& fields);

  std::FILE* out_;
  std::mutex mutex_;
};

}  // namespace service::shell
