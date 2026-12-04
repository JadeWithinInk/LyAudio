package io.github.liangyur.lyaudio

import java.net.DatagramPacket
import java.net.Inet4Address
import java.net.InetAddress
import java.nio.ByteBuffer

internal data class LanSubnet(val local: Inet4Address, val prefix: Int) {
    init { require(prefix in 1..32) }
    private val mask = -1 shl (32 - prefix)
    private val base = ByteBuffer.wrap(local.address).int and mask
    private val last = base or mask.inv()
    val broadcast: InetAddress? get() = if (prefix <= 30) {
        InetAddress.getByAddress(ByteBuffer.allocate(4).putInt(last).array())
    } else null

    fun accepts(address: InetAddress?): Boolean {
        if (address !is Inet4Address || address == local || address.isAnyLocalAddress ||
            address.isLoopbackAddress || address.isMulticastAddress) return false
        val ip = ByteBuffer.wrap(address.address).int
        return (ip and mask) == base && (prefix >= 31 || (ip != base && ip != last))
    }
}

internal data class DiscoveredPc(val host: String, val port: Int)

internal object DiscoveryWire {
    const val PORT = 65527
    val query = "LYFIND01".toByteArray(Charsets.US_ASCII)

    fun reply(subnet: LanSubnet, packet: DatagramPacket): DiscoveredPc? {
        if (!subnet.accepts(packet.address) || packet.length !in 10..14) return null
        val text = String(packet.data, packet.offset, packet.length, Charsets.US_ASCII)
        if (!text.startsWith("LYHERE01:")) return null
        val value = text.substring(9)
        if (!value.all { it in '0'..'9' }) return null
        val port = value.toInt()
        if (port !in 1..65535 || port == PORT || port == 65529) return null
        return DiscoveredPc(packet.address.hostAddress ?: return null, port)
    }
}
