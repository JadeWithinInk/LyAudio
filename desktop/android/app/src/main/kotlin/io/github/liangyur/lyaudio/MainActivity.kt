package io.github.liangyur.lyaudio

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private data class PermissionStart(val route: Route, val result: MethodChannel.Result)
    private var pending: PermissionStart? = null
    private var asking = false
    private var eventSink: EventChannel.EventSink? = null
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var discoveryRunning = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        methods = MethodChannel(messenger, "io.github.liangyur.lyaudio/control").also {
            it.setMethodCallHandler(::onMethod)
        }
        events = EventChannel(messenger, "io.github.liangyur.lyaudio/events").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                    eventSink = sink
                    AudioState.sink = sink
                    sink.success(AudioState.snapshot)
                }
                override fun onCancel(arguments: Any?) {
                    if (AudioState.sink === eventSink) AudioState.sink = null
                    eventSink = null
                }
            })
        }
    }

    override fun onStart() {
        super.onStart()
        AudioState.visible = true
    }

    override fun onStop() {
        AudioState.visible = false
        super.onStop()
    }

    private fun onMethod(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "snapshot" -> result.success(AudioState.snapshot)
                "start" -> {
                    val name = call.argument<String>("route")
                    require(name == "microphone" || name == "computer") { "请选择音频方向" }
                    val host = call.argument<String>("host")?.trim().orEmpty()
                    val port = call.argument<Int>("port") ?: if (name == "microphone") 65529 else 65530
                    require(host.isNotEmpty() && host.length <= 253 && !host.any { it.isWhitespace() } && port in 1..65535) { "请输入有效的电脑地址和端口" }
                    if (asking) { result.error("busy", "系统权限请求尚未完成", null); return }
                    val request = PermissionStart(Route(name, host, port), result)
                    val perms = mutableListOf<String>()
                    if (request.route.mic && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                        perms.add(Manifest.permission.RECORD_AUDIO)
                    }
                    if (Build.VERSION.SDK_INT >= 33 && !getPreferences(MODE_PRIVATE).getBoolean("askedNotifications", false) &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        perms.add(Manifest.permission.POST_NOTIFICATIONS)
                        getPreferences(MODE_PRIVATE).edit().putBoolean("askedNotifications", true).apply()
                    }
                    if (perms.isEmpty()) launch(request) else {
                        pending = request
                        asking = true
                        requestPermissions(perms.toTypedArray(), 271)
                    }
                }
                "stop" -> {
                    pending?.result?.error("cancelled", "已取消启动", null)
                    pending = null
                    stopService(Intent(this, AudioService::class.java))
                    val state = AudioState.snapshot
                    AudioState.set(Route(state["route"] as String, state["host"] as String, state["port"] as Int), "idle")
                    result.success(null)
                }
                "discover" -> {
                    if (discoveryRunning) { result.error("busy", "正在搜索局域网设备", null); return }
                    discoveryRunning = true
                    thread(name = "lyaudio-discovery") {
                        val found = runCatching { LanDiscovery.discover(applicationContext) }
                        runOnUiThread {
                            discoveryRunning = false
                            if (methods != null) found.fold(result::success) { result.error("discovery_failed", it.localizedMessage, null) }
                        }
                    }
                }
                "loadPreferences" -> {
                    val p = getSharedPreferences("mobile", MODE_PRIVATE)
                    result.success(mapOf("host" to p.getString("host", ""), "port" to p.getInt("port", 65530),
                        "theme" to (p.getString("theme", null) ?: when {
                            !p.contains("lightTheme") -> "system"
                            p.getBoolean("lightTheme", false) -> "light"
                            else -> "dark"
                        })))
                }
                "savePreferences" -> {
                    val p = getSharedPreferences("mobile", MODE_PRIVATE).edit()
                    call.argument<String>("host")?.let { p.putString("host", it) }
                    call.argument<Int>("port")?.let { require(it in 1..65535); p.putInt("port", it) }
                    call.argument<String>("theme")?.let { require(it in setOf("system", "light", "dark")); p.putString("theme", it) }
                    p.apply()
                    result.success(null)
                }
                "openAppSettings" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("android_error", e.localizedMessage ?: e.javaClass.simpleName, null)
        }
    }

    private fun launch(request: PermissionStart) {
        val r = request.route
        try {
            val intent = Intent(this, AudioService::class.java).setAction("start")
                .putExtra("route", r.name).putExtra("host", r.host).putExtra("port", r.port)
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent) else startService(intent)
            request.result.success(null)
        } catch (e: Exception) {
            val message = e.localizedMessage ?: "无法启动音频服务"
            request.result.error("service_failed", message, null)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 271) return
        asking = false
        val request = pending ?: return
        pending = null
        if (request.route.mic && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            request.result.error("permission_denied", "未获得麦克风权限，可在系统应用设置中允许录音", null)
        } else launch(request)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        if (AudioState.sink === eventSink) AudioState.sink = null
        pending?.result?.error("cancelled", "权限请求已取消", null)
        pending = null
        methods = null
        events = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
