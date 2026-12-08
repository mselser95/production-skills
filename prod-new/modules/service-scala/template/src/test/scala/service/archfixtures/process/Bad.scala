package service.archfixtures.process

object Bad:
  def run(): Process = ProcessBuilder("true").start().nn
