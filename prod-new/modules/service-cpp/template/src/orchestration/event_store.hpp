// Port: the journal. An append that returns without an error is durable as far as this port promises; `events` returns
// everything appended so far, in order, and is what a restarted writer rebuilds its state from.
#pragma once

#include <expected>
#include <string>
#include <vector>

#include "core/event.hpp"

namespace service::orchestration {

struct StoreError {
  std::string message;  // never carries an amount
};

class EventStore {
 public:
  EventStore() = default;
  EventStore(const EventStore&) = delete;
  EventStore& operator=(const EventStore&) = delete;
  EventStore(EventStore&&) = delete;
  EventStore& operator=(EventStore&&) = delete;
  virtual ~EventStore() = default;

  [[nodiscard]] virtual std::expected<void, StoreError> append(const core::Event& event) = 0;
  [[nodiscard]] virtual std::expected<std::vector<core::Event>, StoreError> events() const = 0;
};

}  // namespace service::orchestration
