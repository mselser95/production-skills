package service.archfixtures.uuid

object Bad:
  def id(): String = java.util.UUID.randomUUID().toString
