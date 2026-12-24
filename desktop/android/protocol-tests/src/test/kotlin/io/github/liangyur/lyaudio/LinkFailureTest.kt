package io.github.liangyur.lyaudio

import java.io.EOFException
import java.io.IOException
import java.net.ConnectException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import org.junit.Assert.*
import org.junit.Test

class LinkFailureTest {
    private val speaker = Route("computer", "192.168.1.9", 65530)
    private val mic = Route("microphone", "192.168.1.9", 65529)
    private fun of(error: Exception, route: Route = speaker, connected: Boolean = false) =
        LinkFailure.of(error, route, "连接电脑", connected)

    @Test fun refusedConnectionNamesTheSwitchToTurnOnAndKeepsTheRawError() {
        val raw = "failed to connect to /192.168.1.9 (port 65530) after 4000ms: isConnected failed: ECONNREFUSED (Connection refused)"
        val failure = of(ConnectException(raw))
        assertTrue(failure.message!!.contains("「开始发送」"))
        assertFalse(failure.message!!.contains("ECONNREFUSED"))
        assertEquals("连接电脑（192.168.1.9:65530）：$raw", failure.detail)
        assertTrue(of(ConnectException(raw), mic).message!!.contains("「开始接收」"))
    }

    @Test fun connectFailuresAreToldApart() {
        assertTrue(of(SocketTimeoutException("failed to connect")).message!!.startsWith("连接电脑超时"))
        assertTrue(of(ConnectException("connect failed: ETIMEDOUT (Connection timed out)")).message!!.startsWith("连接电脑超时"))
        assertTrue(of(ConnectException("connect failed: ENETUNREACH (Network is unreachable)")).message!!.startsWith("无法访问电脑所在的网络"))
        assertTrue(of(UnknownHostException("pc.local")).message!!.contains("192.168.1.9"))
        assertTrue(of(SocketException("other")).message!!.startsWith("无法连接电脑"))
    }

    @Test fun droppedSessionsAreNotReportedAsConnectFailures() {
        val closed = of(EOFException(), connected = true)
        assertTrue(closed.message!!.startsWith("与电脑的连接已断开"))
        assertTrue(closed.detail.endsWith("EOFException"))
        val silent = of(IOException("电脑控制连接中断：Read timed out", SocketTimeoutException("Read timed out")), connected = true)
        assertTrue(silent.message!!.startsWith("电脑没有响应"))
    }

    @Test fun explainedFailuresPassThroughUnchanged() {
        val failure = LinkFailure("说明", "详情")
        assertSame(failure, of(failure))
    }
}
