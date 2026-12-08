// expect: symbol:clock_gettime
extern "C" int clock_gettime(int, void*);
int fixture_value() {
  char buf[16];
  return clock_gettime(1, buf);
}
