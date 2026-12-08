// expect: symbol:rand
extern "C" int rand();
int fixture_value() {
  return rand();
}
