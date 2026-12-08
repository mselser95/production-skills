// expect: data:counter
namespace {
int counter = 0;
}
int fixture_value() {
  return ++counter;
}
