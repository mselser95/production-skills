package service.archfixtures.getenv

object Bad:
  def env(): String | Null = System.getenv("X")
