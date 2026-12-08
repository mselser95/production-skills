package service.shell;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import service.core.Event;
import service.orchestration.EventStore;

/** In-memory journal: process lifetime only. Swap for a durable adapter behind the same port. */
public final class MemoryStore implements EventStore {
  private final List<Event> log = Collections.synchronizedList(new ArrayList<>());

  @Override
  public void append(Event event) {
    log.add(event);
  }

  /** A copy of the journal, oldest first: what a restarted writer feeds to recover. */
  public List<Event> entries() {
    synchronized (log) {
      return List.copyOf(log);
    }
  }

  public int size() {
    return log.size();
  }
}
