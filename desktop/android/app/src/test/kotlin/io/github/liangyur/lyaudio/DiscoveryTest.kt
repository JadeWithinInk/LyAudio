package io.github.liangyur.lyaudio

import java.net.DatagramPacket
import java.net.Inet4Address
import java.net.InetAddress
import org.junit.Assert.*
import org.junit.Test

class DiscoveryTest {
    private val subnet = LanSubnet(InetAddress.getByName("192.168.9.18") as Inet4Address, 23)

    private fun reply(body: String, host: String = "192.168.8.224", port: Int = 53123): DiscoveredPc? {
        val payload = "!$body?".toByteArray(Charsets.US_ASCII)
        return DiscoveryWire.reply(subnet, DatagramPacket(payload, 1, payload.size - 2, InetAddress.getByName(host), port))
    }

    @Test fun usesPhysicalPrefixForDirectedBroadcastAndPeerValidation() {
        assertEquals("192.168.9.255", subnet.broadcast?.hostAddress)
        for (bad in listOf("192.168.9.18", "192.168.8.0", "192.168.9.255", "192.168.10.1",
            "0.0.0.0", "127.0.0.1", "239.1.2.3", "::1")) {
            assertNull(bad, reply("LYHERE01:40000", bad))
        }
        assertNotNull(reply("LYHERE01:40000", "192.168.8.255"))
        val pointToPoint = LanSubnet(InetAddress.getByName("10.20.0.2") as Inet4Address, 31)
        assertNull(pointToPoint.broadcast)
        assertTrue(pointToPoint.accepts(InetAddress.getByName("10.20.0.3")))
    }

    @Test fun queriesAndReplyFormatsKeepTheirOwnPorts() {
        assertEquals(listOf(65527 to "LYFIND01", 65528 to "ASDISC01"),
            DiscoveryWire.queries.map { (port, bytes) -> port to String(bytes, Charsets.US_ASCII) })
        assertEquals(DiscoveredPc("192.168.8.224", 30000, true), reply("LYHERE01:30000"))
        assertEquals(DiscoveredPc("192.168.8.224", 53123, false), reply("ASHERE01"))
        assertNull(reply("ASHERE01", port = 65529))
        for (bad in listOf("LYHERE01", "LYHERE01:", "LYHERE01:0", "LYHERE01:65536", "LYHERE01:65527",
            "LYHERE01:65528", "LYHERE01:65529", "LYHERE01:+123", "LYHERE01: 80", "LYHERE01:80\n",
            "ASHERE01:", "LYFIND01", "LYHERE01:123456789")) {
            assertNull(bad, reply(bad))
        }
    }

    @Test fun deduplicatesRepliesAcrossSocketsAndPrefersModernAdvertisedPort() {
        val old = reply("ASHERE01")!!
        val modern = reply("LYHERE01:41000")!!
        val second = reply("ASHERE01", "192.168.9.105", 65530)!!
        val expected = listOf(modern to "wifi", second to "ethernet")
        assertEquals(expected, DiscoveryWire.merge(listOf(old to "ethernet", modern to "wifi",
            modern to "ethernet", second to "ethernet", old to "wifi")))
        assertEquals(expected, DiscoveryWire.merge(listOf(modern to "wifi", old to "ethernet", second to "ethernet")))
    }
}
