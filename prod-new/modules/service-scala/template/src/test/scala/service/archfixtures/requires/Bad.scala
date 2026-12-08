package service.archfixtures.requires

object Bad:
  def check(n: Int): Unit = require(n > 0)
