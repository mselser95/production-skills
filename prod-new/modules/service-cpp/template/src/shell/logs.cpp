#include "shell/logs.hpp"

#include <array>
#include <chrono>
#include <ctime>

namespace service::shell {

std::string json_escape(std::string_view s) {
  static constexpr std::string_view kHex = "0123456789abcdef";
  std::string out;
  out.reserve(s.size());
  for (const char c : s) {
    const auto u = static_cast<unsigned char>(c);
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (u < 0x20U || u == 0x7FU) {
          out += "\\u00";
          out.push_back(kHex[u >> 4U]);
          out.push_back(kHex[u & 0xFU]);
        } else {
          out.push_back(c);
        }
    }
  }
  return out;
}

std::string format_line(std::string_view ts, std::string_view level, std::string_view msg, const Fields& fields) {
  std::string out =
      R"({"ts":")" + json_escape(ts) + R"(","level":")" + json_escape(level) + R"(","msg":")" + json_escape(msg) + "\"";
  for (const auto& [key, value] : fields) {
    out += ",\"" + json_escape(key) + "\":\"" + json_escape(value) + "\"";
  }
  out += "}";
  return out;
}

void Logger::info(std::string_view msg, const Fields& fields) {
  write("info", msg, fields);
}
void Logger::error(std::string_view msg, const Fields& fields) {
  write("error", msg, fields);
}

void Logger::write(std::string_view level, std::string_view msg, const Fields& fields) {
  if (out_ == nullptr) {
    return;  // a logger with no sink (tests)
  }
  const auto now = std::chrono::system_clock::now();
  const std::time_t secs = std::chrono::system_clock::to_time_t(now);
  std::tm parts{};
  gmtime_r(&secs, &parts);
  std::array<char, 32> ts{};
  (void)std::strftime(ts.data(), ts.size(), "%Y-%m-%dT%H:%M:%SZ", &parts);
  const std::string line = format_line(ts.data(), level, msg, fields);
  const std::lock_guard lock(mutex_);
  (void)std::fputs(line.c_str(), out_);
  (void)std::fputc('\n', out_);
  (void)std::fflush(out_);
}

}  // namespace service::shell
