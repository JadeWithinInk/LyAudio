package io.github.liangyur.lyaudio

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.Callable
import java.util.concurrent.Executors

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

internal data class DiscoveredPc(val host: String, val port: Int, val modern: Boolean)

internal object DiscoveryWire {
    val queries = listOf(65527 to "LYFIND01".toByteArray(Charsets.US_ASCII),
        65528 to "ASDISC01".toByteArray(Charsets.US_ASCII))

    fun reply(subnet: LanSubnet, packet: DatagramPacket): DiscoveredPc? {
        if (!subnet.accepts(packet.address) || packet.length !in 8..14) return null
        val text = String(packet.data, packet.offset, packet.length, Charsets.US_ASCII)
        val modern = text.startsWith("LYHERE01:")
        val port = when {
            modern -> {
                val value = text.substring(9)
                if (value.isEmpty() || !value.all { it in '0'..'9' }) return null
                value.toIntOrNull() ?: return null
            }
            text == "ASHERE01" -> packet.port
            else -> return null
        }
        if (port !in 1..65535 || port in 65528..65529 || (modern && port == 65527)) return null
        return DiscoveredPc(packet.address.hostAddress ?: return null, port, modern)
    }

    fun <T> merge(responses: List<Pair<DiscoveredPc, T>>): List<Pair<DiscoveredPc, T>> {
        val hosts = linkedMapOf<String, Pair<DiscoveredPc, T>>()
        for (entry in responses) {
            val host = entry.first
            val previous = hosts[host.host]
            if (previous == null || (host.modern && !previous.first.modern)) hosts[host.host] = entry
        }
        return hosts.values.toList()
    }
}

internal object LanDiscovery {
    private data class Path(val network: Network, val subnet: LanSubnet)
    @Volatile private var discovered = emptyMap<String, Network>()

    @Suppress("DEPRECATION")
    private fun paths(context: Context): List<Path> {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val preferred = connectivity.activeNetwork
        return connectivity.allNetworks.sortedBy { if (it == preferred) 0 else 1 }.flatMap { network ->
            val caps = connectivity.getNetworkCapabilities(network) ?: return@flatMap emptyList()
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
                (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))) {
                return@flatMap emptyList()
            }
            connectivity.getLinkProperties(network)?.linkAddresses.orEmpty().mapNotNull { link ->
                val ip = link.address as? Inet4Address ?: return@mapNotNull null
                if (ip.isLoopbackAddress || ip.isAnyLocalAddress || link.prefixLength !in 1..32) null
                else Path(network, LanSubnet(ip, link.prefixLength))
            }
        }.distinct()
    }

    fun matchingNetwork(context: Context, address: InetAddress?): Network? {
        if (address !is Inet4Address || address.isLoopbackAddress) return null
        val candidates = paths(context).filter { it.subnet.accepts(address) }
        val remembered = address.hostAddress?.let(discovered::get)
        return candidates.firstOrNull { it.network == remembered }?.network
            ?: candidates.maxByOrNull { it.subnet.prefix }?.network
    }

    fun discover(context: Context): List<Map<String, Any>> {
        val active = paths(context).filter { it.subnet.broadcast != null }
        if (active.isEmpty()) {
            discovered = emptyMap()
            throw IOException("未找到可广播的 Wi-Fi 或以太网 IPv4 连接")
        }
        val workers = Executors.newFixedThreadPool(minOf(active.size, 4))
        val replies = try {
            workers.invokeAll(active.map { path -> Callable { runCatching { probe(path) } } })
                .map { it.get() }
        } finally {
            workers.shutdownNow()
        }
        if (replies.none { it.isSuccess }) throw IOException("无法在局域网接口上搜索电脑", replies.first().exceptionOrNull())
        val pcs = DiscoveryWire.merge(replies.flatMap { it.getOrNull().orEmpty() })
        discovered = pcs.associate { (pc, network) -> pc.host to network }
        return pcs.map { (pc, _) -> mapOf("host" to pc.host, "port" to pc.port, "name" to pc.host) }
    }

    private fun probe(path: Path): List<Pair<DiscoveredPc, Network>> {
        val destination = path.subnet.broadcast ?: return emptyList()
        val results = linkedSetOf<DiscoveredPc>()
        DatagramSocket(null).use { socket ->
            path.network.bindSocket(socket)
            socket.broadcast = true
            socket.bind(InetSocketAddress(path.subnet.local, 0))
            val bytes = ByteArray(15)
            val packet = DatagramPacket(bytes, bytes.size)
            repeat(2) {
                var sent = false
                var failure: IOException? = null
                for ((port, query) in DiscoveryWire.queries) {
                    try {
                        socket.send(DatagramPacket(query, query.size, destination, port))
                        sent = true
                    } catch (e: IOException) { failure = e }
                }
                if (!sent) throw failure ?: IOException("无法发送 UDP 发现请求")
                val deadline = System.nanoTime() + 650_000_000L
                while (true) {
                    val remaining = deadline - System.nanoTime()
                    if (remaining <= 0) break
                    socket.soTimeout = (remaining / 1_000_000L).coerceAtLeast(1L).toInt()
                    packet.length = bytes.size
                    try { socket.receive(packet) } catch (_: SocketTimeoutException) { break }
                    DiscoveryWire.reply(path.subnet, packet)?.let(results::add)
                }
            }
        }
        return results.map { it to path.network }
    }
}
