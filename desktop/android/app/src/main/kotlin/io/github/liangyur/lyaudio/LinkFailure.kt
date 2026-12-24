package io.github.liangyur.lyaudio

import java.io.IOException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException

internal data class Route(val name: String, val host: String, val port: Int) {
    val mic: Boolean get() = name == "microphone"
}

internal class LinkFailure(message: String, val detail: String, cause: Throwable? = null) : IOException(message, cause) {
    companion object {
        fun of(error: Exception, route: Route, stage: String, connected: Boolean): LinkFailure =
            error as? LinkFailure ?: LinkFailure(explain(error, route, connected),
                "$stage（${route.host}:${route.port}）：${error.localizedMessage ?: error.javaClass.simpleName}", error)

        private fun explain(error: Exception, route: Route, connected: Boolean): String {
            val chain = generateSequence<Throwable>(error) { it.cause }.take(8).toList()
            fun errno(vararg names: String) = chain.any { e -> names.any { e.message?.contains(it) == true } }
            val timeout = chain.any { it is SocketTimeoutException } || errno("ETIMEDOUT")
            return when {
                connected && timeout -> "电脑没有响应，连接已断开。请确认网络稳定，且电脑上的 LyAudio 仍在运行。"
                connected -> "与电脑的连接已断开。请确认电脑上的 LyAudio 仍在运行。"
                chain.any { it is UnknownHostException } -> "找不到电脑「${route.host}」。请检查填写的地址。"
                errno("ECONNREFUSED") ->
                    if (route.mic) "电脑没有开启麦克风接收。请在电脑版 LyAudio 的「手机麦克风」中点「开始接收」。"
                    else "电脑没有开启声音发送。请在电脑版 LyAudio 的「电脑声音」中点「开始发送」。"
                timeout -> "连接电脑超时。请确认手机和电脑在同一局域网，且电脑防火墙允许 LyAudio。"
                chain.any { it is NoRouteToHostException } || errno("EHOSTUNREACH", "ENETUNREACH") ->
                    "无法访问电脑所在的网络。请确认手机和电脑在同一局域网。"
                else -> "无法连接电脑。请确认地址正确，且手机和电脑在同一局域网。"
            }
        }
    }
}
