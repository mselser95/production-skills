package service.archfixtures.monitor

object Bad:
  def locked(): Int = synchronized(1)
