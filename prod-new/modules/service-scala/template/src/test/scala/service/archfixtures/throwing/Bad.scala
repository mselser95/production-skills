package service.archfixtures.throwing

object Bad:
  def fail(): Int = throw IllegalStateException("domain error as exception")
