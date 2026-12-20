package com.feiniu.music

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.MethodChannel

/**
 * 零跑（Leapmotor）2024 款起车机的方向盘媒体键。
 *
 * 来源与许可：本文件**改写自**
 * [Wh1t3co1azZ/DiPlay-Leapmotor](https://github.com/Wh1t3co1azZ/DiPlay-Leapmotor)
 * 的 `Leapmotor24WheelKeys.kt`（分支 `leapmotor-24-27`，GPL-3.0，版权归其作者）。
 * 沿用了其协议解析与 350 ms 判重策略，把 CarPlay 通路换成本项目的
 * audio_service + MethodChannel 播放控制，并去掉其 adb 配置入口与车辆数据读取。
 * 因此本文件作为衍生作品按 **GPL-3.0** 提供；完整的来源与改动清单见仓库根目录
 * 的 `THIRD_PARTY_NOTICES.md`。若再分发请保留署名与许可信息。
 *
 * 协议：
 *
 * ```
 * action : com.leapmotor.steerwheelcontrol.media
 * extra  : action (int)   1 -> 上一首   4 -> 下一首   7 -> 播放/暂停   其它忽略
 * ```
 *
 * 比 2021–2023 那代（4 类通道 × 38 个 action）简单得多，这一代只有一条广播、
 * 一个 int、三个有效值；音量与电话键归车机，不在这里处理。
 *
 * ## 为什么要去重
 *
 * 2024+ 车机上**同一次物理按键会产生两条事件**：车机自家的这条广播，以及一条
 * 普通的 Android 媒体键 KeyEvent（后者经 MediaSession 到达 audio_service，由
 * app 自己处理）。两条都响应就会「切两首」或「暂停后立刻播放」。
 *
 * 因此两条通道共用一个 350 ms 的去重窗口（比 2021–2023 的 250 ms 宽，因为两条
 * 路径的时延差比单通道内部的抖动大得多）：
 *
 * - 广播在路上先到：本类 [claim] 放行，并通知 Dart 执行；
 * - Dart 侧收到媒体键后会先调 [claimAndroidKey]，窗口内同按钮的第二次被丢弃。
 *
 * 窗口状态放在原生侧，两条通道共用同一份，避免 Dart 与 Kotlin 各留一份互相打架。
 */
object LeapmotorWheelKeys {
    private const val TAG = "FeiNiuLeapWheel"

    /** 车机方向盘媒体键广播。 */
    private const val ACTION_MEDIA = "com.leapmotor.steerwheelcontrol.media"
    private const val EXTRA_ACTION = "action"

    private const val DUPLICATE_WINDOW_MILLIS = 350L

    /** 与 Dart 侧约定的按钮编号（判重只比较编号是否相同）。 */
    const val BUTTON_PLAY_PAUSE = 3
    const val BUTTON_NEXT = 4
    const val BUTTON_PREVIOUS = 5

    private val mainHandler = Handler(Looper.getMainLooper())

    private var appContext: Context? = null
    private var receiver: BroadcastReceiver? = null
    private var channel: MethodChannel? = null

    @Volatile
    private var enabled = false

    private var lastButton = 0
    private var lastUptimeMillis = 0L

    /** 打开 / 关闭接收。开关关闭时立刻注销，不留后台广播接收器。 */
    @Synchronized
    fun setEnabled(context: Context, ch: MethodChannel?, on: Boolean) {
        appContext = context.applicationContext
        channel = ch
        enabled = on
        if (on) {
            register()
        } else {
            unregister()
        }
    }

    /** Flutter 引擎重建时刷新通道引用（接收器不注销，后台播放仍能响应方控）。 */
    @Synchronized
    fun updateChannel(ch: MethodChannel?) {
        channel = ch
    }

    @Synchronized
    private fun register() {
        if (receiver != null) return
        val context = appContext ?: return
        val created = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, intent: Intent) {
                // 与 DiPlay 一致：先拿 goAsync，把解析放到主线程队列里，
                // 保证 onReceive 立即返回，不会因为主线程忙而 ANR。
                val pending = goAsync()
                mainHandler.post {
                    try {
                        handle(intent)
                    } catch (t: Throwable) {
                        Log.w(TAG, "handle failed", t)
                    } finally {
                        runCatching { pending.finish() }
                    }
                }
            }
        }
        val registered = runCatching {
            val filter = IntentFilter(ACTION_MEDIA)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                // 这条广播来自车机自己的控制服务，不一定是特权 UID，
                // 因此必须 EXPORTED 才能收到（DiPlay 踩过这个坑）。
                context.registerReceiver(created, filter, Context.RECEIVER_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                context.registerReceiver(created, filter)
            }
            true
        }.getOrElse { t ->
            Log.w(TAG, "registerReceiver failed", t)
            false
        }
        receiver = if (registered) created else null
        Log.i(TAG, "listening on $ACTION_MEDIA registered=$registered enabled=$enabled")
    }

    @Synchronized
    private fun unregister() {
        receiver?.let { runCatching { appContext?.unregisterReceiver(it) } }
        receiver = null
        Log.i(TAG, "unregistered")
    }

    /** 车机 int 载荷 → 按钮编号；其它值（音量、电话等）返回 null 表示不接管。 */
    fun buttonOf(action: Int): Int? = when (action) {
        1 -> BUTTON_PREVIOUS
        4 -> BUTTON_NEXT
        7 -> BUTTON_PLAY_PAUSE
        else -> null
    }

    /**
     * 是否应当执行本次按键。[route] 只用于日志，判重只看按钮与时间。
     */
    @Synchronized
    fun claim(button: Int, route: String): Boolean {
        val now = SystemClock.uptimeMillis()
        if (button == lastButton && now - lastUptimeMillis < DUPLICATE_WINDOW_MILLIS) {
            Log.i(TAG, "duplicate suppressed route=$route button=$button")
            return false
        }
        lastButton = button
        lastUptimeMillis = now
        Log.i(TAG, "claim route=$route button=$button")
        return true
    }

    /** 供 Dart 侧（audio_service 的媒体键通路）判断是否与刚到的广播重复。 */
    @Synchronized
    fun claimAndroidKey(button: Int): Boolean = claim(button, "android")

    private fun handle(intent: Intent?) {
        if (!enabled) return
        if (intent?.action != ACTION_MEDIA) return
        val raw = runCatching { intent.getIntExtra(EXTRA_ACTION, -1) }.getOrDefault(-1)
        val button = buttonOf(raw)
        if (button == null) {
            Log.i(TAG, "ignored action=$raw")
            return
        }
        if (!claim(button, "factory")) return
        val ch = channel
        if (ch == null) {
            Log.i(TAG, "key dropped (no channel) button=$button")
            return
        }
        mainHandler.post {
            runCatching {
                ch.invokeMethod("onWheelKey", mapOf("button" to button, "raw" to raw))
            }.onFailure { Log.w(TAG, "invokeMethod failed", it) }
        }
    }
}
