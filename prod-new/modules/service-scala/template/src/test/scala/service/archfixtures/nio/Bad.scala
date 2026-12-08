package service.archfixtures.nio

object Bad:
  def read(): Boolean = java.nio.file.Files.exists(java.nio.file.Path.of("x"))
