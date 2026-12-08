// expect: symbol:time
extern "C" long time(long*);
long fixture_value() {
  return time(nullptr);
}
