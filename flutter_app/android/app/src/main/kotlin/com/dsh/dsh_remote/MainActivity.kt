package com.dsh.dsh_remote

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.PixelCopy
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    /**
     * 使用 TextureView 而不是独立 SurfaceView 渲染：
     * 嵌入层会在 onStop 把 FlutterView 设为 GONE，SurfaceView 的 Surface 随之销毁，
     * 回前台重建时必然露出窗口底色闪一帧；TextureView 的 SurfaceTexture 在 View
     * 隐藏期间保持存活，最后画面能原样保留到恢复首帧，不需要重绘整页。
     */
    override fun getRenderMode(): RenderMode = RenderMode.texture

    private val channelName = "dsh/native_notifications"
    private val pinChannelName = "dsh/pin_shortcut"
    private val biometricChannelName = "dsh/biometric"
    private val windowChannelName = "dsh/window"

    /** 桌面快捷方式或通知带回来的会话 id，Flutter 消费一次就清掉。 */
    private var pendingSessionId: String? = null
    private var pinChannel: MethodChannel? = null

    private val channelId = "dsh_task_done"

    /** Flutter 当前实际主题底色；窗口背景始终跟着它走，避免露出系统白/黑。 */
    private var baseBackgroundColor: Int = Color.WHITE
    /** 退到后台时抓下的最后一帧，回到前台先垫在窗口背景上，等 Flutter 新帧覆盖。 */
    private var snapshot: Bitmap? = null
    private var snapshotShowing = false
    private var snapshotGeneration = 0
    private var activityResumed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Android 12+ 关闭系统启动页的淡出动画，避免启动/返回时闪一下。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { splashScreenView -> splashScreenView.remove() }
        }
        super.onCreate(savedInstanceState)
        pendingSessionId = intent?.getStringExtra("sessionId")?.takeIf { it.isNotEmpty() }
        baseBackgroundColor = getColor(R.color.app_background)
        window.setBackgroundDrawable(ColorDrawable(baseBackgroundColor))
        ensureChannel()
    }

    override fun onPause() {
        activityResumed = false
        // 趁窗口仍在前台、TextureView 内容完整时抓最后一帧；onStop 里再抓会被
        // 嵌入层隐藏后的画面污染，恢复时垫底反而闪成空白。
        captureWindowSnapshot()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        // Flutter 首帧监听会清掉快照；这里留一个兜底，避免长时间占着大图。
        window.decorView.postDelayed({
            if (activityResumed) clearSnapshotBackground()
        }, 1200)
    }

    override fun onStop() {
        // onPause 已抓好的最后一帧先垫到窗口背景，再交给父类隐藏 FlutterView。
        showSnapshotBackground()
        super.onStop()
    }

    private fun captureWindowSnapshot() {
        if (isFinishing || isDestroyed) return
        val w = window.decorView.width
        val h = window.decorView.height
        if (w <= 0 || h <= 0) return
        val bitmap = try {
            Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        } catch (_: Throwable) {
            return
        }
        val generation = ++snapshotGeneration
        try {
            PixelCopy.request(
                window,
                bitmap,
                { result ->
                    if (generation != snapshotGeneration) {
                        bitmap.recycle()
                        return@request
                    }
                    if (result == PixelCopy.SUCCESS) {
                        if (snapshotShowing) {
                            snapshotShowing = false
                            window.setBackgroundDrawable(ColorDrawable(baseBackgroundColor))
                        }
                        snapshot?.recycle()
                        snapshot = bitmap
                        if (!activityResumed) showSnapshotBackground()
                    } else {
                        bitmap.recycle()
                    }
                },
                Handler(Looper.getMainLooper())
            )
        } catch (_: Throwable) {
            bitmap.recycle()
        }
    }

    private fun showSnapshotBackground() {
        val bmp = snapshot ?: return
        if (bmp.isRecycled) return
        val drawable = BitmapDrawable(resources, bmp).apply { gravity = Gravity.FILL }
        window.setBackgroundDrawable(drawable)
        snapshotShowing = true
    }

    private fun clearSnapshotBackground() {
        if (!snapshotShowing) return
        snapshotShowing = false
        window.setBackgroundDrawable(ColorDrawable(baseBackgroundColor))
        snapshot?.recycle()
        snapshot = null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.renderer.addIsDisplayingFlutterUiListener(object : FlutterUiDisplayListener {
            override fun onFlutterUiDisplayed() {
                clearSnapshotBackground()
            }

            override fun onFlutterUiNoLongerDisplayed() {}
        })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, windowChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setBackgroundColor" -> {
                        val c = (call.arguments as? Number)?.toInt()
                        if (c != null) {
                            baseBackgroundColor = c
                            if (!snapshotShowing) {
                                window.setBackgroundDrawable(ColorDrawable(c))
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestPermission" -> {
                        requestNotificationPermission()
                        result.success(null)
                    }
                    "areNotificationsEnabled" -> {
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                            nm.areNotificationsEnabled()
                        } else true
                        result.success(ok)
                    }
                    "notify" -> {
                        val title = call.argument<String>("title") ?: "任务输出完成"
                        val body = call.argument<String>("body") ?: ""
                        val sessionId = call.argument<String>("sessionId") ?: ""
                        showNotification(title, body, sessionId)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        val pc = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pinChannelName)
        pinChannel = pc
        pc.setMethodCallHandler { call, result ->
            when (call.method) {
                "pinChatShortcut" -> {
                    val sessionId = call.argument<String>("sessionId") ?: ""
                    val title = call.argument<String>("title") ?: "DSH 会话"
                    result.success(pinChatShortcut(sessionId, title))
                }
                "getPendingSessionId" -> {
                    val id = pendingSessionId
                    pendingSessionId = null
                    result.success(id)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, biometricChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> {
                        val bm = BiometricManager.from(this)
                        val ok = bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) ==
                            BiometricManager.BIOMETRIC_SUCCESS
                        result.success(ok)
                    }
                    "authenticate" -> {
                        val bm = BiometricManager.from(this)
                        if (bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) !=
                            BiometricManager.BIOMETRIC_SUCCESS
                        ) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val executor: Executor = Executors.newSingleThreadExecutor()
                        val prompt = BiometricPrompt(
                            this@MainActivity,
                            executor,
                            object : BiometricPrompt.AuthenticationCallback() {
                                override fun onAuthenticationSucceeded(
                                    authResult: BiometricPrompt.AuthenticationResult
                                ) {
                                    result.success(true)
                                }

                                override fun onAuthenticationError(code: Int, message: CharSequence) {
                                    result.success(false)
                                }

                                override fun onAuthenticationFailed() {
                                }
                            }
                        )
                        val desc = call.argument<String>("reason") ?: "验证后打开这条聊天"
                        prompt.authenticate(
                            BiometricPrompt.PromptInfo.Builder()
                                .setTitle("DSH 锁定")
                                .setSubtitle(desc)
                                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK)
                                .setNegativeButtonText("取消")
                                .build()
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val sid = intent.getStringExtra("sessionId")?.takeIf { it.isNotEmpty() }
        if (sid != null) {
            pendingSessionId = sid
            pinChannel?.invokeMethod("shortcutOpened", sid)
        }
    }

    /** 钉一条桌面快捷方式；返回是否成功（API 25+，安卓 7.1+）。 */
    private fun pinChatShortcut(sessionId: String, title: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) return false
        if (sessionId.isEmpty()) return false
        val sm = getSystemService(Context.SHORTCUT_SERVICE) as? ShortcutManager ?: return false
        if (!sm.isRequestPinShortcutSupported) return false
        val i = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            putExtra("sessionId", sessionId)
        }
        val si = ShortcutInfo.Builder(this, "dsh-session-$sessionId")
            .setShortLabel(title.take(10))
            .setLongLabel(title.take(25))
            .setIcon(android.graphics.drawable.Icon.createWithResource(this, applicationInfo.icon))
            .setIntent(i)
            .build()
        return try {
            sm.requestPinShortcut(si, null)
        } catch (e: Exception) {
            false
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(channelId) == null) {
                val ch = NotificationChannel(
                    channelId,
                    "任务输出完成",
                    NotificationManager.IMPORTANCE_HIGH
                )
                ch.description = "任务完成通知"
                ch.enableVibration(true)
                nm.createNotificationChannel(ch)
            }
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33) {
            if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1001)
            }
        }
    }

    private fun showNotification(title: String, body: String, sessionId: String) {
        ensureChannel()
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val open = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (sessionId.isNotEmpty()) putExtra("sessionId", sessionId)
        }
        var pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pendingFlags = pendingFlags or PendingIntent.FLAG_IMMUTABLE
        }
        val pi = PendingIntent.getActivity(this, 0, open, pendingFlags)
        val builder: Notification.Builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val n = builder
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pi)
            .setPriority(Notification.PRIORITY_HIGH)
            .build()
        nm.notify((sessionId.hashCode() and 0x7fffffff).let { if (it == 0) 10086 else it }, n)
    }
}