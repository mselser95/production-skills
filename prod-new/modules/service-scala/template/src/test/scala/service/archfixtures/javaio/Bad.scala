package service.archfixtures.javaio

object Bad:
  def file(): java.io.File = java.io.File("x")
