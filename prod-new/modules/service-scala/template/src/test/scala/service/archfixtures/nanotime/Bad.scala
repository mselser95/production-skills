package service.archfixtures.nanotime

object Bad:
  def now(): Long = System.nanoTime()
