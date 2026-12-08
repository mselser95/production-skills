// expect: symbol:exit
extern "C" [[noreturn]] void exit(int);
void fixture_value() {
  exit(3);
}
