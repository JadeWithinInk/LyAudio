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

    @Test fun usesLyAudioDiscoveryPortAndAdvertisedPlaybackPort() {
        assertEquals(65527, DiscoveryWire.PORT)
        assertEquals("LYFIND01", String(DiscoveryWire.query, Charsets.US_ASCII))
        assertEquals(DiscoveredPc("192.168.8.224", 30000), reply("LYHERE01:30000"))
        assertEquals(DiscoveredPc("192.168.8.224", 65528), reply("LYHERE01:65528"))
        for (bad in listOf("LYHERE01", "LYHERE01:", "LYHERE01:0", "LYHERE01:65536", "LYHERE01:65527",
            "LYHERE01:65529", "LYHERE01:+123", "LYHERE01: 80", "LYHERE01:80\n",
            "LYFIND01", "LYHERE01:123456789")) {
            assertNull(bad, reply(bad))
        }
    }
}
