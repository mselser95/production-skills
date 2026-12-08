package service.archfixtures.javarandom

object Bad:
  def roll(): Int = java.util.Random().nextInt()
