package io.github.liangyur.lyaudio

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import org.junit.Assert.*
import org.junit.Test

class WireTest {
    private fun input(vararg bytes: Int) = DataInputStream(ByteArray(bytes.size) { bytes[it].toByte() }.inputStream())

    @Test fun microphoneRequiresAckAndUsesExactMagic() {
        val wire = ByteArrayOutputStream()
        Wire.microphone(input(1), DataOutputStream(wire))
        assertArrayEquals("ASMIC001".toByteArray(), wire.toByteArray())
        assertThrows(IllegalArgumentException::class.java) { Wire.microphone(input(0), DataOutputStream(wire)) }
    }

    @Test fun pcCommandsAreLittleEndianAndKeepUnknownProtobufFields() {
        val wire = ByteArrayOutputStream()
        val output = DataOutputStream(wire)
        val format = Wire.format(input(1,0,0,0,10,0,0,0, 8,1, 16,2, 24,128,247,2, 32,7), output)
        assertEquals(AudioSpec(1, 2, 48000), format)
        assertArrayEquals(byteArrayOf(52,18,0,0), Wire.start(input(2,0,0,0,52,18,0,0), output))
        Wire.heartbeat(input(3,0,0,0), output)
        assertArrayEquals(byteArrayOf(1,0,0,0, 2,0,0,0, 3,0,0,0), wire.toByteArray())
    }

    @Test fun peakReadsEveryEncodingWithinTheGivenLength() {
        fun bytes(vararg values: Int) = ByteArray(values.size) { values[it].toByte() }
        fun peak(encoding: Int, data: ByteArray, length: Int = data.size) = AudioSpec(encoding, 1, 48000).peak(data, length)
        val float = bytes(0,0,0,0x3f, 0,0,0xc0,0x7f, 0,0,0x80,0xbe, 0,0,0,0x40)
        assertEquals(0.5, peak(1, float, 12), 0.0)
        assertEquals(1.0, peak(1, float), 0.0)
        assertEquals(0.5, peak(2, bytes(128, 192, 0), 2), 0.0)
        assertEquals(1.0, peak(2, bytes(128, 192, 0)), 0.0)
        assertEquals(0.5, peak(3, bytes(0,0x40, 0,0xe0)), 0.0)
        assertEquals(1.0, peak(3, bytes(0,0x80)), 0.0)
        assertEquals(0.5, peak(4, bytes(0,0,0x20, 0,0,0xc0)), 0.0)
        assertEquals(1.0, peak(5, bytes(0,0,0,0x10, 0,0,0,0x80)), 0.0)
        assertEquals(0.0, peak(5, bytes(0,0,0,0x80), 3), 0.0)
        assertEquals(12, AudioSpec(4, 4, 48000).frameBytes)
    }

    @Test fun rejectsUnknownEncodingAndOversizedMessages() {
        val out = DataOutputStream(ByteArrayOutputStream())
        assertThrows(IllegalArgumentException::class.java) { Wire.format(input(1,0,0,0,1,16,0,0), out) }
        assertThrows(IllegalArgumentException::class.java) { Wire.format(input(1,0,0,0,8,0,0,0, 8,7,16,2,24,128,247,2), out) }
        assertThrows(IllegalArgumentException::class.java) { Wire.start(input(2,0,0,0,0,0,0,0), out) }
    }
}
