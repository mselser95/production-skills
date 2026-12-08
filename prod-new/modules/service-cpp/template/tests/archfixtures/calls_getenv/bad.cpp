// expect: symbol:getenv
extern "C" char* getenv(const char*);
bool fixture_value() {
  return getenv("HOME") != nullptr;
}
