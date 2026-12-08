// The template's journal: an in-memory EventStore. Durability is none (process lifetime); a real service replaces this
// adapter. `fail_next` is the fault-injection seam the tests use to prove a failing journal leaves the state unchanged.
#pragma once

#include <mutex>
#include <vector>

#include "orchestration/event_store.hpp"

namespace service::shell {

class MemoryStore final : public orchestration::EventStore {
 public:
  explicit MemoryStore(std::vector<core::Event> seed = {}) : events_(std::move(seed)) {}

  [[nodiscard]] std::expected<void, orchestration::StoreError> append(const core::Event& event) override {
    const std::lock_guard lock(mutex_);
    if (failures_ > 0) {
      --failures_;
      return std::unexpected(orchestration::StoreError{"journal unavailable"});
    }
    events_.push_back(event);
    return {};
  }

  [[nodiscard]] std::expected<std::vector<core::Event>, orchestration::StoreError> events() const override {
    const std::lock_guard lock(mutex_);
    return events_;
  }

  void fail_next(int count) {
    const std::lock_guard lock(mutex_);
    failures_ = count;
  }

 private:
  mutable std::mutex mutex_;
  std::vector<core::Event> events_;
  int failures_{0};
};

}  // namespace service::shell
