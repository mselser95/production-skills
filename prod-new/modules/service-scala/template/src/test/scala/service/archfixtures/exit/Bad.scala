package service.archfixtures.exit

object Bad:
  def stop(): Unit = System.exit(1)
