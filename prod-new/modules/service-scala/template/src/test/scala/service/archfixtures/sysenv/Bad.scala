package service.archfixtures.sysenv

object Bad:
  def env(): Map[String, String] = sys.env
