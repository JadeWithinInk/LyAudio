package io.github.liangyur.lyaudio

import com.google.protobuf.CodedInputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException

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
}
