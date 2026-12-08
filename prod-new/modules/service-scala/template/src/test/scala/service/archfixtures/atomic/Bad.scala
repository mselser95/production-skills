package service.archfixtures.atomic

object Bad:
  val counter: java.util.concurrent.atomic.AtomicLong = java.util.concurrent.atomic.AtomicLong(0L)
