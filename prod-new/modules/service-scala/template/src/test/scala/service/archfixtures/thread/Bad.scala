package service.archfixtures.thread

object Bad:
  def pause(): Unit = Thread.sleep(1L)
