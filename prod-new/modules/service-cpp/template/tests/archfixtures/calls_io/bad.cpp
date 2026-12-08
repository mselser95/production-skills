// expect: symbol:puts
extern "C" int puts(const char*);
int fixture_value() {
  return puts("x");
}
