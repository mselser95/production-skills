// The idempotency index: the ids of the most recent `capacity` applied events, a bounded FIFO. Insertion is O(1)
// amortised; when the window is full the oldest id is forgotten, so a retry older than the window is treated as a new
// event. Size the window above your clients' maximum retry horizon (events per retry horizon, not seconds).
// A value owned by one writer (`LedgerService`); it holds no lock.
#pragma once

#include <cstddef>
#include <deque>
#include <expected>
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

namespace service::orchestration {

inline constexpr std::size_t kDefaultWindow = 100'000;
inline constexpr std::size_t kMaxWindow = 1'000'000;

enum class WindowError : unsigned char { CapacityOutOfRange };

class SeenWindow {
 public:
  /// A window of 1..kMaxWindow ids; anything else is refused (no exception).
  [[nodiscard]] static std::expected<SeenWindow, WindowError> create(std::size_t capacity);

  [[nodiscard]] bool contains(std::string_view id) const;
  /// Live path: an id already present stays where it is; a new id joins at the back and the oldest may leave.
  void add(std::string_view id);
  /// Replay path: an id already present moves to the back, the position of its LAST occurrence in the journal.
  void replay(std::string_view id);
  [[nodiscard]] std::size_t size() const noexcept { return order_.size(); }
  [[nodiscard]] std::size_t capacity() const noexcept { return capacity_; }
  /// An empty window of the same capacity (what a recovery fills).
  [[nodiscard]] SeenWindow cleared() const { return SeenWindow(capacity_); }
  /// The members, oldest first (what a recovery must reproduce).
  [[nodiscard]] std::vector<std::string> members() const;

 private:
  explicit SeenWindow(std::size_t capacity) : capacity_(capacity) {}

  std::size_t capacity_;
  std::deque<std::string> order_;
  std::unordered_set<std::string> ids_;
};

}  // namespace service::orchestration
