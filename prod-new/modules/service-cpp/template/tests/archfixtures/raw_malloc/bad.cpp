// expect: source:malloc
extern "C" void* malloc(unsigned long);
extern "C" void free(void*);
int fixture_value() {
  void* p = malloc(8);
  free(p);
  return 1;
}
