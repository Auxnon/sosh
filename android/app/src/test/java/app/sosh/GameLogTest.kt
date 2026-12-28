package app.sosh

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GameLogTest {
    @Test
    fun noSessionsInIt() {
        val said = GameLog.redact("ws://x/socket?vsn=2.0.0&token=abc_DEF-123 ua sosh-token/s3cret-T0ken sosh-enter/4 Bearer zzz.yyy ticket=q1w2")
        for (secret in listOf("abc_DEF", "s3cret", "zzz", "q1w2")) assertFalse(secret, secret in said)
        assertTrue("sosh-enter/4" in said)
    }

    @Test
    fun repeatsAreCountedAndItsLengthIsKept() {
        GameLog.lines.clear()
        repeat(50) { GameLog.add("gpu error: too wide", bad = true); GameLog.add("another") }
        assertEquals(listOf(50, 50), GameLog.lines.map { it.times })
        repeat(1000) { GameLog.add("line $it") }
        assertEquals(400, GameLog.lines.size)
        assertEquals("line 999", GameLog.lines.last().text)
    }
}
