package io.github.liangyur.lyaudio

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.math.abs
import kotlin.math.max

internal data class Route(val name: String, val host: String, val port: Int) {
    val mic: Boolean get() = name == "microphone"
}

internal class AudioLink(private val context: Context, private val route: Route, private val onActive: () -> Unit, private val onPeak: (Double) -> Unit) {
    private val tcp = Socket()
    @Volatile private var udp: DatagramSocket? = null
    @Volatile private var closed = false
    @Volatile private var lastMicData = 0L
    private val failure = AtomicReference<Exception?>()
    private var peak = 0.0
    private var reportAt = 0L
    private var stage = "连接电脑"

    fun close() {
        closed = true
        runCatching { tcp.close() }
        udp?.close()
    }

    fun checkProgress() {
        val tick = lastMicData
        if (!closed && tick != 0L && SystemClock.elapsedRealtime() - tick > 10_000) {
            failure.compareAndSet(null, IOException("超过 10 秒未能向电脑发送麦克风数据"))
            close()
        }
    }

    fun run() {
        try {
            if (closed) return
            tcp.tcpNoDelay = true
            val peer = InetSocketAddress(route.host, route.port)
            val lan = LanDiscovery.matchingNetwork(context, peer.address)
            lan?.bindSocket(tcp)
            tcp.connect(peer, 4000)
            tcp.soTimeout = 5000
            val input = DataInputStream(tcp.getInputStream())
            val out = DataOutputStream(tcp.getOutputStream())
            if (route.mic) mic(input, out) else play(input, out, lan)
            failure.get()?.let { throw it }
        } catch (e: IOException) {
            throw failure.get() ?: IOException("$stage（${route.host}:${route.port}）：${e.localizedMessage ?: e.javaClass.simpleName}", e)
        } finally {
            close()
        }
    }

    private fun meter(value: Double) {
        peak = max(peak, value)
        val now = SystemClock.elapsedRealtime()
        if (now >= reportAt) {
            onPeak(peak.coerceIn(0.0, 1.0))
            peak = 0.0
            reportAt = now + 100
        }
    }

    @SuppressLint("MissingPermission")
    private fun mic(input: DataInputStream, out: DataOutputStream) {
        stage = "确认手机麦克风协议"
        Wire.microphone(input, out)
        val minimum = AudioRecord.getMinBufferSize(48000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        check(minimum > 0) { "手机不支持 48 kHz 单声道麦克风采集（$minimum）" }
        val recorder = AudioRecord.Builder().setAudioSource(MediaRecorder.AudioSource.MIC)
            .setAudioFormat(AudioFormat.Builder().setSampleRate(48000).setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            .setBufferSizeInBytes(max(minimum, 3840)).build()
        try {
            if (closed) return
            check(recorder.state == AudioRecord.STATE_INITIALIZED) { "麦克风初始化失败" }
            recorder.startRecording()
            check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "系统未开始录音，请检查麦克风权限和系统麦克风开关" }
            val samples = ShortArray(480)
            val bytes = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            val shorts = bytes.asShortBuffer()
            lastMicData = SystemClock.elapsedRealtime()
            stage = "发送麦克风音频"
            onActive()
            while (!closed) {
                val n = recorder.read(samples, 0, samples.size, AudioRecord.READ_NON_BLOCKING)
                check(n >= 0) { "麦克风读取失败（AudioRecord $n）" }
                if (n == 0) { meter(0.0); Thread.sleep(3); continue }
                shorts.clear()
                shorts.put(samples, 0, n)
                out.write(bytes.array(), 0, n * 2)
                lastMicData = SystemClock.elapsedRealtime()
                var amplitude = 0
                for (i in 0 until n) amplitude = max(amplitude, abs(samples[i].toInt()))
                meter(amplitude / 32768.0)
            }
        } finally {
            lastMicData = 0
            recorder.release()
        }
    }

    private fun play(input: DataInputStream, out: DataOutputStream, lan: android.net.Network?) {
        stage = "协商电脑播放格式"
        val spec = Wire.format(input, out)
        val mask = channelMask(spec.channels)
        val encoding = when (spec.encoding) {
            1 -> AudioFormat.ENCODING_PCM_FLOAT
            2 -> AudioFormat.ENCODING_PCM_8BIT
            3 -> AudioFormat.ENCODING_PCM_16BIT
            4, 5 -> {
                require(Build.VERSION.SDK_INT >= 31) { "该电脑选择了 24/32 位 PCM；请将电脑输出设为 16 位或浮点，或使用 Android 12 以上版本" }
                if (spec.encoding == 4) AudioFormat.ENCODING_PCM_24BIT_PACKED else AudioFormat.ENCODING_PCM_32BIT
            }
            else -> error("未知 PCM 编码")
        }
        val minimum = AudioTrack.getMinBufferSize(spec.rate, mask, encoding)
        require(minimum > 0) { "手机不支持电脑输出的 ${spec.rate} Hz / ${spec.channels} 声道 / 编码 ${spec.encoding}" }
        val track = AudioTrack.Builder().setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(spec.rate).setEncoding(encoding).setChannelMask(mask).build())
            .setBufferSizeInBytes(minimum * 2).setTransferMode(AudioTrack.MODE_STREAM).build()
        try {
            check(track.state == AudioTrack.STATE_INITIALIZED) { "手机音频输出初始化失败" }
            stage = "注册播放会话"
            val registration = Wire.start(input, out)
            DatagramSocket(null).use { socket ->
                udp = socket
                if (closed) return
                lan?.bindSocket(socket)
                socket.bind(InetSocketAddress(tcp.localAddress, 0))
                socket.connect(tcp.inetAddress, route.port)
                socket.soTimeout = 250
                val register = DatagramPacket(registration, registration.size)
                socket.send(register)
                tcp.soTimeout = 8500
                val control = thread(name = "lyaudio-heartbeat", isDaemon = true) {
                    try {
                        while (!closed) {
                            Wire.heartbeat(input, out)
                        }
                    } catch (e: Exception) {
                        if (!closed) {
                            failure.compareAndSet(null, IOException("电脑控制连接中断：${e.localizedMessage ?: e.javaClass.simpleName}", e))
                            socket.close()
                        }
                    }
                }
                try {
                    track.play()
                    stage = "播放电脑音频"
                    onActive()
                    val data = ByteArray(65507)
                    val packet = DatagramPacket(data, data.size)
                    val direct = ByteBuffer.allocateDirect(data.size).order(ByteOrder.LITTLE_ENDIAN)
                    var registrations = 1
                    var nextRegistration = SystemClock.elapsedRealtime() + 1000
                    while (!closed) {
                        packet.length = data.size
                        try { socket.receive(packet) } catch (_: SocketTimeoutException) {
                            meter(0.0)
                            if (registrations < 3 && SystemClock.elapsedRealtime() >= nextRegistration) {
                                socket.send(register); registrations++; nextRegistration += 1000
                            }
                            continue
                        }
                        registrations = 3
                        val n = packet.length
                        if (n == 0 || n % (spec.bytesPerSample * spec.channels) != 0) continue
                        direct.clear(); direct.put(data, 0, n); direct.flip()
                        meter(packetPeak(direct.asReadOnlyBuffer().order(ByteOrder.LITTLE_ENDIAN), spec.encoding))
                        while (!closed && direct.hasRemaining()) {
                            val wrote = track.write(direct, direct.remaining(), AudioTrack.WRITE_NON_BLOCKING)
                            check(wrote >= 0) { "音频输出写入失败（AudioTrack $wrote）" }
                            if (wrote == 0) Thread.sleep(2)
                            failure.get()?.let { throw it }
                        }
                    }
                } finally {
                    close()
                    control.join(500)
                }
            }
        } finally {
            track.release()
        }
    }

    private fun channelMask(channels: Int): Int = when (channels) {
        1 -> AudioFormat.CHANNEL_OUT_MONO
        2 -> AudioFormat.CHANNEL_OUT_STEREO
        3 -> AudioFormat.CHANNEL_OUT_STEREO or AudioFormat.CHANNEL_OUT_FRONT_CENTER
        4 -> AudioFormat.CHANNEL_OUT_QUAD
        5 -> AudioFormat.CHANNEL_OUT_QUAD or AudioFormat.CHANNEL_OUT_FRONT_CENTER
        6 -> AudioFormat.CHANNEL_OUT_5POINT1
        7 -> AudioFormat.CHANNEL_OUT_5POINT1 or AudioFormat.CHANNEL_OUT_BACK_CENTER
        8 -> AudioFormat.CHANNEL_OUT_7POINT1_SURROUND
        else -> error("不支持 $channels 声道")
    }

    private fun packetPeak(samples: ByteBuffer, encoding: Int): Double {
        var amplitude = 0.0
        while (samples.hasRemaining()) {
            val value = when (encoding) {
                1 -> samples.float.toDouble()
                2 -> ((samples.get().toInt() and 255) - 128) / 128.0
                3 -> samples.short / 32768.0
                4 -> {
                    val a = samples.get().toInt() and 255
                    val b = samples.get().toInt() and 255
                    (a or (b shl 8) or (samples.get().toInt() shl 16)) / 8388608.0
                }
                else -> samples.int / 2147483648.0
            }
            if (value.isFinite()) amplitude = max(amplitude, abs(value))
        }
        return amplitude.coerceAtMost(1.0)
    }
}
