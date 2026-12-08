package service.archfixtures.future

object Bad:
  def later(): scala.concurrent.Future[Int] = scala.concurrent.Future.successful(1)
