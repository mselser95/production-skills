// expect: source:try
int fixture_value() {
  try {
    return 1;
  } catch (...) {
    return 2;
  }
}
