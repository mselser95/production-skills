#include "harness.hpp"
#include "test_support.hpp"

using service::orchestration::SeenWindow;
using service::orchestration::WindowError;

TEST(a_window_holds_one_to_a_million_ids) {
  CHECK(SeenWindow::create(0).error() == WindowError::CapacityOutOfRange);
  CHECK(SeenWindow::create(1).has_value());
  CHECK(SeenWindow::create(1'000'000).has_value());
  CHECK(!SeenWindow::create(1'000'001).has_value());
}

TEST(the_oldest_id_leaves_when_the_window_is_full) {
  auto w = support::window(2);
  w.add("a");
  w.add("b");
  w.add("c");
  CHECK(!w.contains("a"));
  CHECK(w.contains("b") && w.contains("c"));
  CHECK_EQ(w.size(), std::size_t{2});
}

TEST(add_leaves_a_member_where_it_is_and_replay_moves_it_to_the_back) {
  auto w = support::window(3);
  w.add("a");
  w.add("b");
  w.add("a");
  CHECK((w.members() == std::vector<std::string>{"a", "b"}));
  w.replay("a");
  CHECK((w.members() == std::vector<std::string>{"b", "a"}));
}
