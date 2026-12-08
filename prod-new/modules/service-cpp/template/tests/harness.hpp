// A tiny in-repo test harness (the unit has no third-party dependency, test code included). Tests register
// themselves at static-initialisation time; `tests/main.cpp` runs them and prints ONE summary line that the Makefile
// and the module check read: `tests: N run, F failed, S skipped`. Zero tests, a failure or a skipped test is red.
#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace testing {

struct Case {
  const char* name;
  void (*fn)();
};

struct Registry {
  std::vector<Case> cases;
  int failures{0};  // of the case that is running
  int skipped{0};
  static Registry& get();
};

struct Registrar {
  Registrar(const char* name, void (*fn)()) { Registry::get().cases.push_back(Case{name, fn}); }
};

inline void fail(const char* file, int line, const std::string& what) {
  ++Registry::get().failures;
  std::fprintf(stderr, "  FAIL %s:%d: %s\n", file, line, what.c_str());
}

inline void skip(const char* file, int line) {
  ++Registry::get().skipped;
  std::fprintf(stderr, "  SKIP %s:%d\n", file, line);
}

/// The seed of the randomized tests: fixed, printed with every property failure, overridable with TEST_SEED.
std::uint64_t seed();

}  // namespace testing

#define TEST(name)                                                        \
  static void test_##name();                                              \
  static const ::testing::Registrar registrar_##name(#name, test_##name); \
  static void test_##name()

#define CHECK(cond)                               \
  do {                                            \
    if (!(cond))                                  \
      ::testing::fail(__FILE__, __LINE__, #cond); \
  } while (false)

#define CHECK_EQ(a, b)                                   \
  do {                                                   \
    if (!((a) == (b)))                                   \
      ::testing::fail(__FILE__, __LINE__, #a " == " #b); \
  } while (false)

#define CHECK_MSG(cond, msg)                                                  \
  do {                                                                        \
    if (!(cond))                                                              \
      ::testing::fail(__FILE__, __LINE__, std::string(#cond " -- ") + (msg)); \
  } while (false)

#define SKIP_TEST() ::testing::skip(__FILE__, __LINE__)
