package service.orchestration

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class SeenWindowTest {
    @Test
    fun theOldestIdIsEvictedWhenTheWindowOverflows() {
        val w = SeenWindow(3)
        for (id in listOf("a", "b", "c", "d")) {
            w.add(id)
        }
        assertFalse(w.contains("a"))
        assertTrue(w.contains("b") && w.contains("c") && w.contains("d"))
        assertEquals(3, w.size())
    }

    @Test
    fun theSizeNeverExceedsTheCapacityWhateverIsAdded() {
        val w = SeenWindow(100)
        for (i in 0 until 10_000) {
            w.add("id$i")
        }
        assertEquals(100, w.size())
        assertTrue(w.contains("id9999"))
        assertFalse(w.contains("id9899"))
    }

    @Test
    fun addingAKnownIdChangesNothing() {
        val w = SeenWindow(2)
        w.add("a")
        w.add("a")
        w.add("b")
        assertTrue(w.contains("a"))
        assertEquals(2, w.size())
    }

    @Test
    fun aWindowMustHoldAtLeastOneId() {
        assertThrows(IllegalArgumentException::class.java) { SeenWindow(0) }
    }

    @Test
    fun movingAnIdToTheBackMakesItTheNewestAndAnUnknownIdIsJustAdded() {
        val w = SeenWindow(3)
        for (id in listOf("a", "b", "c")) {
            w.add(id)
        }
        w.moveToBack("a")
        w.add("d")
        assertFalse(w.contains("b"))
        assertTrue(w.contains("a") && w.contains("c") && w.contains("d"))
        w.moveToBack("e")
        assertFalse(w.contains("c"))
        assertEquals(3, w.size())
    }
}
