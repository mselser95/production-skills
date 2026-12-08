package service.archfixtures.mutable

object Bad:
  def buffer(): scala.collection.mutable.ArrayBuffer[Int] = scala.collection.mutable.ArrayBuffer.empty[Int]
