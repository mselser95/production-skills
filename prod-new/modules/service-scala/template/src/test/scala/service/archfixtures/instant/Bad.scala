package service.archfixtures.instant

object Bad:
  def now(): java.time.Instant = java.time.Instant.now().nn
