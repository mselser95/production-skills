// expect: data:
int fixture_value() {
  static int calls = 0;
  return ++calls;
}
