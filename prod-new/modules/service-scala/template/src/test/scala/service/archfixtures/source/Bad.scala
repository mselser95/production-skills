package service.archfixtures.source

object Bad:
  def read(): String = scala.io.Source.fromFile("x").mkString
