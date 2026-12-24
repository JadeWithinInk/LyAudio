package io.github.liangyur.lyaudio

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import io.flutter.plugin.common.EventChannel
import java.io.IOException
import java.util.concurrent.Executors

internal object AudioState {
    var sink: EventChannel.EventSink? = null
    @Volatile var visible = false
    var snapshot: Map<String, Any> = mapOf("event" to "state", "route" to "microphone", "state" to "idle",
        "host" to "", "port" to 65529, "message" to "", "detail" to "",
        "progress" to "", "delay" to 0)
        private set

    fun set(route: Route, phase: String, message: String = "", detail: String = "", progress: String = "", delay: Int = 0) {
        snapshot = mapOf("event" to "state", "route" to route.name, "state" to phase,
            "host" to route.host, "port" to route.port, "message" to message, "detail" to detail,
            "progress" to progress, "delay" to delay)
        sink?.success(snapshot)
    }

    fun level(route: Route, peak: Double) {
        sink?.success(mapOf("event" to "level", "route" to route.name, "peak" to peak))
    }
}

class AudioService : Service() {
    private companion object { const val MAX_RETRY = 3 }

    private val main = Handler(Looper.getMainLooper())
    private val audio = Executors.newSingleThreadExecutor { work ->
        Thread({
            runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO) }
            work.run()
        }, "lyaudio-audio")
    }
    private var current: AudioLink? = null
    private var selected: Route? = null
    private val watchdog = object : Runnable {
        override fun run() {
            current?.checkProgress()
            main.postDelayed(this, 1000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java)
                .createNotificationChannel(NotificationChannel("audio", "局域网音频", NotificationManager.IMPORTANCE_LOW))
        }
        main.post(watchdog)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != "start") {
            stopLink()
            selected?.let { AudioState.set(it, "idle") }
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelfResult(startId)
            return START_NOT_STICKY
        }
        val name = intent.getStringExtra("route") ?: return START_NOT_STICKY
        val host = intent.getStringExtra("host") ?: return START_NOT_STICKY
        val route = Route(name, host, intent.getIntExtra("port", if (name == "microphone") 65529 else 65530))
        stopLink()
        selected = route
        try {
            val notice = notification(route, "连接中")
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(654, notice, if (route.mic) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else startForeground(654, notice)
            attempt(route, 0)
        } catch (e: Exception) {
            AudioState.set(route, "error", e.localizedMessage ?: "前台音频服务启动失败")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelfResult(startId)
        }
        return START_NOT_STICKY
    }

    private fun attempt(route: Route, retry: Int) {
        lateinit var link: AudioLink
        var connected = false
        link = AudioLink(applicationContext, route, {
            main.post {
                if (current === link) {
                    connected = true
                    AudioState.set(route, "active")
                    getSystemService(NotificationManager::class.java).notify(654, notification(route, "已连接"))
                }
            }
        }, { peak -> if (AudioState.visible) main.post { if (current === link) AudioState.level(route, peak) } })
        current = link
        AudioState.set(route, "connecting", progress = if (retry == 0) "" else "$retry/$MAX_RETRY")
        audio.execute {
            try {
                link.run()
            } catch (e: Exception) {
                main.post {
                    if (current !== link) return@post
                    val message = e.localizedMessage ?: e.javaClass.simpleName
                    val detail = (e as? LinkFailure)?.detail.orEmpty()
                    if ((connected || retry > 0) && retry < MAX_RETRY && e is IOException) {
                        val delay = 1L shl retry
                        AudioState.set(route, "connecting", message, detail, "${retry + 1}/$MAX_RETRY", delay.toInt())
                        getSystemService(NotificationManager::class.java).notify(654, notification(route, "等待重连"))
                        main.postDelayed({ if (current === link) attempt(route, retry + 1) }, delay * 1000)
                    } else {
                        current = null
                        AudioState.set(route, "error", message, detail)
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            }
        }
    }

    private fun notification(route: Route, status: String): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(this, 1, Intent(this, AudioService::class.java).setAction("stop"),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "audio") else Notification.Builder(this)
        return builder.setSmallIcon(R.drawable.ic_notification).setContentTitle(if (route.mic) "LyAudio · 手机麦克风" else "LyAudio · 收听电脑")
            .setContentText("$status · ${route.host}:${route.port}").setOnlyAlertOnce(true).setOngoing(true)
            .setContentIntent(open).addAction(Notification.Action.Builder(null, "停止", stop).build()).build()
    }

    private fun stopLink() {
        val link = current
        current = null
        link?.close()
    }

    override fun onDestroy() {
        val wasRunning = current != null
        stopLink()
        main.removeCallbacksAndMessages(null)
        audio.shutdownNow()
        if (wasRunning) selected?.let { AudioState.set(it, "idle") }
        super.onDestroy()
    }
}
