package service.archfixtures.clock

object Bad:
  def now(): Long = System.currentTimeMillis()
