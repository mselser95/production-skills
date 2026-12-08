package service.orchestration

class SeenWindowSuite extends munit.FunSuite:
  test("the oldest id is evicted when the window overflows"):
    val w = SeenWindow(3)
    Seq("a", "b", "c", "d").foreach(w.add)
    assert(!w.contains("a"))
    assert(w.contains("b") && w.contains("c") && w.contains("d"))
    assertEquals(w.size, 3)

  test("the size never exceeds the capacity whatever is added"):
    val w = SeenWindow(100)
    (0 until 10_000).foreach(i => w.add(s"id$i"))
    assertEquals(w.size, 100)
    assert(w.contains("id9999"))
    assert(!w.contains("id9899"))

  test("adding a known id moves it to the back of the window"):
    val w = SeenWindow(2)
    w.add("a")
    w.add("b")
    w.add("a")
    assertEquals(w.members, Vector("b", "a"))
    w.add("c")
    // "b" was the oldest after the move: it is evicted, "a" stays
    assertEquals(w.members, Vector("a", "c"))
    assertEquals(w.size, 2)

  test("a window must hold at least one id"):
    intercept[IllegalArgumentException](SeenWindow(0))
