// expect: source:new
int fixture_value() {
  int* p = new int(3);
  const int v = *p;
  delete p;
  return v;
}
