// expect: symbol:pthread_self
extern "C" unsigned long pthread_self();
unsigned long fixture_value() {
  return pthread_self();
}
