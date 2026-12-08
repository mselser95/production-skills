package service.orchestration;

import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.Set;

/**
 * The idempotency index: a FIFO count window over the last {@code capacity} APPLIED event ids (a
 * hash set for membership, a deque for eviction order; insert, evict and contains are O(1)). A
 * duplicate hit does not refresh an id. The memory bound is exact and needs no clock. Not
 * thread-safe on its own: {@link LedgerService} reads and writes it under the same lock as the
 * apply. An id older than the window is forgotten, so a retry that late is applied again.
 */
final class SeenWindow {
  private final int capacity;
  private final Set<String> members = new HashSet<>();
  private final ArrayDeque<String> order = new ArrayDeque<>();

  SeenWindow(int capacity) {
    if (capacity < 1) {
      throw new IllegalArgumentException("the idempotency window must hold at least one id");
    }
    this.capacity = capacity;
  }

  boolean contains(String id) {
    return members.contains(id);
  }

  void add(String id) {
    if (!members.add(id)) {
      return;
    }
    order.addLast(id);
    if (order.size() > capacity) {
      members.remove(order.removeFirst());
    }
  }

  /**
   * Recovery only: records the journaled APPLICATION of an id. If the id is already held, its older
   * position is dropped and it moves to the back, because live a second application can only follow
   * the eviction of the first, so the last application is the most recent one.
   */
  void refresh(String id) {
    if (members.contains(id)) {
      order.remove(id);
      members.remove(id);
    }
    add(id);
  }

  /** The held ids, oldest first. */
  java.util.List<String> ids() {
    return java.util.List.copyOf(order);
  }

  int size() {
    return order.size();
  }
}
