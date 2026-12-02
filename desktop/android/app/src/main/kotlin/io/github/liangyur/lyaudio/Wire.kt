package io.github.liangyur.lyaudio

import com.google.protobuf.CodedInputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.SocketException
import java.net.SocketTimeoutException

internal data class AudioSpec(val encoding: Int, val channels: Int, val rate: Int) {
    val bytesPerSample: Int get() = when (encoding) { 1, 5 -> 4; 2 -> 1; 3 -> 2; 4 -> 3; else -> error("未知编码 $encoding") }
}

internal object Wire {
    fun int(input: DataInputStream): Int = Integer.reverseBytes(input.readInt())

    fun send(out: DataOutputStream, value: Int) {
        out.writeInt(Integer.reverseBytes(value))
        out.flush()
    }

    fun microphone(input: DataInputStream, out: DataOutputStream) {
        out.write("ASMIC001".toByteArray(Charsets.US_ASCII))
        out.flush()
        require(input.readUnsignedByte() == 1) { "电脑拒绝了 ASMIC001 麦克风协议" }
    }

    fun format(input: DataInputStream, out: DataOutputStream): AudioSpec {
        send(out, 1)
        require(int(input) == 1) { "电脑未返回音频格式命令" }
        val size = int(input)
        require(size in 1..4096) { "电脑返回的音频格式长度无效：$size" }
        val bytes = ByteArray(size).also { input.readFully(it) }
        val proto = CodedInputStream.newInstance(bytes)
        var encoding = 0; var channels = 0; var rate = 0
        while (!proto.isAtEnd) {
            when (val tag = proto.readTag()) {
                8 -> encoding = proto.readEnum()
                16 -> channels = proto.readInt32()
                24 -> rate = proto.readInt32()
                else -> require(proto.skipField(tag)) { "电脑音频格式字段无效" }
            }
        }
        require(encoding in 1..5 && channels in 1..8 && rate in 4000..384000) {
            "电脑音频格式不受支持：编码 $encoding，$channels 声道，$rate Hz"
        }
        return AudioSpec(encoding, channels, rate)
    }

    fun start(input: DataInputStream, out: DataOutputStream): ByteArray {
        send(out, 2)
        require(int(input) == 2) { "电脑未确认播放请求" }
        val id = int(input)
        require(id > 0) { "电脑返回的播放会话编号无效" }
        return ByteArray(4) { (id ushr (it * 8)).toByte() }
    }

    fun heartbeat(input: DataInputStream, out: DataOutputStream) {
        if (int(input) != 3) throw IOException("收到未知的电脑控制命令")
        send(out, 3)
    }

    fun discover(): List<Map<String, Any>> {
        val targets = linkedSetOf(InetAddress.getByName("255.255.255.255"))
        try {
            NetworkInterface.getNetworkInterfaces()?.asSequence()?.filter { it.isUp && !it.isLoopback }
                ?.forEach { nic -> nic.interfaceAddresses.mapNotNullTo(targets) { it.broadcast } }
        } catch (_: SocketException) {}
        val found = linkedSetOf<Pair<String, Int>>()
        DatagramSocket().use { socket ->
            socket.broadcast = true
            socket.soTimeout = 200
            val query = "ASDISC01".toByteArray(Charsets.US_ASCII)
            repeat(2) {
                var sent = false
                var failure: IOException? = null
                for (ip in targets) {
                    try { socket.send(DatagramPacket(query, query.size, ip, 65528)); sent = true }
                    catch (e: IOException) { failure = e }
                }
                if (!sent) throw failure ?: IOException("无法发送局域网发现请求")
                val deadline = System.nanoTime() + 650_000_000L
                val bytes = ByteArray(9)
                val packet = DatagramPacket(bytes, bytes.size)
                while (System.nanoTime() < deadline) {
                    packet.length = bytes.size
                    try { socket.receive(packet) } catch (_: SocketTimeoutException) { continue }
                    if (packet.length == 8 && String(bytes, 0, 8, Charsets.US_ASCII) == "ASHERE01") {
                        packet.address.hostAddress?.let { found.add(it to packet.port) }
                    }
                }
            }
        }
        return found.map { (host, port) -> mapOf("host" to host, "port" to port, "name" to host) }
    }
}
