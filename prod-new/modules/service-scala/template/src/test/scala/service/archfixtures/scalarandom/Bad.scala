package service.archfixtures.scalarandom

object Bad:
  def roll(): Int = scala.util.Random.nextInt()
