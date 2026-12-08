#include <cstdlib>
#include <cstring>

#include "harness.hpp"

namespace testing {

Registry& Registry::get() {
  static Registry registry;
  return registry;
}

std::uint64_t seed() {
  if (const char* env = std::getenv("TEST_SEED"); env != nullptr) {
    return std::strtoull(env, nullptr, 10);
  }
  return 20260101ULL;
}

}  // namespace testing

int main() {
  auto& registry = testing::Registry::get();
  int run = 0;
  int failed = 0;
  // TEST_ONLY=<substring> runs only the tests whose name contains it (to repeat one test); the summary still demands N
  // >= 1
  const char* only = std::getenv("TEST_ONLY");
  for (const auto& test : registry.cases) {
    if (only != nullptr && std::strstr(test.name, only) == nullptr) {
      continue;
    }
    registry.failures = 0;
    std::fprintf(stderr, "[ RUN ] %s\n", test.name);
    test.fn();
    ++run;
    if (registry.failures > 0) {
      ++failed;
      std::fprintf(stderr, "[ FAIL ] %s (seed %llu)\n", test.name, static_cast<unsigned long long>(testing::seed()));
    }
  }
  std::printf("tests: %d run, %d failed, %d skipped\n", run, failed, registry.skipped);
  return (run > 0 && failed == 0 && registry.skipped == 0) ? 0 : 1;
}
