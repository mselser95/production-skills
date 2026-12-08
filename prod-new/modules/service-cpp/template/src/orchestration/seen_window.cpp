#include "orchestration/seen_window.hpp"

#include <algorithm>

namespace service::orchestration {

std::expected<SeenWindow, WindowError> SeenWindow::create(std::size_t capacity) {
  if (capacity < 1 || capacity > kMaxWindow) {
    return std::unexpected(WindowError::CapacityOutOfRange);
  }
  return SeenWindow(capacity);
}

bool SeenWindow::contains(std::string_view id) const {
  return ids_.contains(std::string(id));
}

void SeenWindow::add(std::string_view id) {
  std::string key(id);
  if (ids_.contains(key)) {
    return;
  }
  ids_.insert(key);
  order_.push_back(std::move(key));
  if (order_.size() > capacity_) {
    ids_.erase(order_.front());
    order_.pop_front();
  }
}

void SeenWindow::replay(std::string_view id) {
  const std::string key(id);
  if (ids_.contains(key)) {
    const auto it = std::ranges::find(order_, key);
    order_.erase(it);
    ids_.erase(key);
  }
  add(id);
}

std::vector<std::string> SeenWindow::members() const {
  return {order_.begin(), order_.end()};
}

}  // namespace service::orchestration
