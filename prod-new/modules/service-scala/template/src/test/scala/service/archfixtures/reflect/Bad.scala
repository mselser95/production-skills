package service.archfixtures.reflect

object Bad:
  def load(): Class[?] = Class.forName("java.lang.String").nn
