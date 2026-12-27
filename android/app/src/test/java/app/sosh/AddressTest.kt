package app.sosh

import app.sosh.net.Api
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What can be typed for a server's address (`ServerScreen`), as in desktop/src/store.rs. */
class AddressTest {
    @Test
    fun addresses() {
        assertEquals("https://sosh-test.makeavoy.com", Api.address(" Sosh-Test.makeavoy.com/ "))
        assertEquals("http://localhost:4000", Api.address("localhost:4000"))
        assertEquals("http://192.168.1.4:4000", Api.address("192.168.1.4:4000"))
        assertEquals("http://x.org", Api.address("http://x.org"))
        for (bad in listOf("", "  ", "ftp://x", "https://", "a b", "https://x/y", "https://me@x")) assertNull(bad, Api.address(bad))
    }
}
