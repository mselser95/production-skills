package service.core;

/** What deciding one event produced. */
public enum Outcome {
  APPLIED,
  DUPLICATE,
  REJECTED,
  INVALID
}
