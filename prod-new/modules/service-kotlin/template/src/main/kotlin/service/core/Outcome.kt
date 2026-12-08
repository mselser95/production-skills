package service.core

/** What deciding one event produced. */
enum class Outcome {
    APPLIED,
    DUPLICATE,
    REJECTED,
    INVALID,
}
