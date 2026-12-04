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

    @Test fun rejectsUnknownEncodingAndOversizedMessages() {
        val out = DataOutputStream(ByteArrayOutputStream())
        assertThrows(IllegalArgumentException::class.java) { Wire.format(input(1,0,0,0,1,16,0,0), out) }
        assertThrows(IllegalArgumentException::class.java) { Wire.format(input(1,0,0,0,8,0,0,0, 8,7,16,2,24,128,247,2), out) }
        assertThrows(IllegalArgumentException::class.java) { Wire.start(input(2,0,0,0,0,0,0,0), out) }
    }
}
