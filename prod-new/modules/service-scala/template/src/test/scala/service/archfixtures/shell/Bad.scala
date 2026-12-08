package service.archfixtures.shell

object Bad:
  def port(): Int = service.shell.Config.EnvPort.length
