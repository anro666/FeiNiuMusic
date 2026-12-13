package com.feiniu.music

import android.os.Bundle
import android.os.Handler
import android.os.Looper

/**
 * 跑跑桌面（零跑 carhome）副屏歌词的私有协议写入器。
 *
 * 逆向酷狗 car 定制包（cn.kuwo.autolite）与 BlackBox 容器运行时后确认：
 * 跑跑桌面渲染副屏歌词时，读的是 `MediaMetadata.extras` 里的一个嵌套 Bundle：
 *
 * ```
 * extras["com.carhome.media.KUGOU_LYRICS"] = Bundle {
 *     "track_id": 歌曲 id
 *     "format":   "lrc" / "krc"
 *     "content":  歌词文本（lrc 为整首带时间轴的文本）
 * }
 * ```
 *
 * 酷狗因此「不跳」：整首 LRC 只在切歌时写一次，播放期间元数据零变化，
 * 跑跑桌面自己按进度滚词。而飞牛此前把歌词逐行写进 artist / displaySubtitle，
 * 每换一句就产生一次元数据变更，跑跑桌面把它当成换歌，重放入场动画。
 *
 * audio_service 0.18.x 的 Dart → 原生 extras 转换只支持 Integer/Long/String/
 * Boolean/Double，嵌套 Map 会被静默丢弃，因此这里直接在原生侧反射拿到
 * `AudioService` 的 `MediaSessionCompat`，把 Bundle 合并进当前 metadata 后
 * 重新 setMetadata。全程反射，不依赖 audio_service 的编译期类型。
 */
object CarHomeLyricsBridge {

    private const val KUGOU_KEY = "com.carhome.media.KUGOU_LYRICS"
    private const val LUNA_KEY = "com.carhome.media.LUNA_LYRICS"

    /** 一次注入的结果，供 Dart 侧决定是否重试。 */
    enum class Result { OK, NO_SESSION, MEDIA_MISMATCH, FAILED }

    /**
     * 把整首 LRC 注入当前媒体会话。
     *
     * @param songId 期望的媒体 id；与当前会话不一致时返回 MEDIA_MISMATCH，
     *               由 Dart 侧稍后重试（audio_service 的 setMetadata 是异步的）。
     * @param lrc    整首歌词的 LRC 文本。
     * @param alsoLuna 同时写一份 `LUNA_LYRICS`（汽水音乐那条线），部分 ROM 读它。
     */
    fun attach(
        songId: String,
        lrc: String,
        alsoLuna: Boolean = true,
    ): Result {
        if (lrc.isBlank()) return Result.FAILED
        return try {
            val serviceClass = Class.forName("com.ryanheise.audioservice.AudioService")
            val service = serviceClass
                .getDeclaredField("instance")
                .apply { isAccessible = true }
                .get(null) ?: return Result.NO_SESSION

            val session = serviceClass
                .getDeclaredField("mediaSession")
                .apply { isAccessible = true }
                .get(service) ?: return Result.NO_SESSION

            val sessionClass = session.javaClass
            val controller = sessionClass.getMethod("getController").invoke(session)
                ?: return Result.NO_SESSION
            val metadata = controller.javaClass.getMethod("getMetadata").invoke(controller)
                ?: return Result.NO_SESSION

            val metadataClass = metadata.javaClass
            val currentId = try {
                metadataClass.getMethod("getString", String::class.java)
                    .invoke(metadata, "android.media.metadata.MEDIA_ID") as? String
            } catch (_: Throwable) {
                null
            }
            if (!songId.isNullOrEmpty() && currentId != null && currentId != songId) {
                // 会话里还是上一首（audio_service 尚未把新 metadata 设进去）。
                return Result.MEDIA_MISMATCH
            }

            val payload = Bundle().apply {
                putString("track_id", songId)
                putString("format", "lrc")
                putString("content", lrc)
            }

            val builderClass = Class.forName(metadataClass.name + "\$Builder")
            val builder = builderClass
                .getConstructor(metadataClass)
                .newInstance(metadata)
            builderClass
                .getMethod("putBundle", String::class.java, Bundle::class.java)
                .invoke(builder, KUGOU_KEY, payload)
            if (alsoLuna) {
                builderClass
                    .getMethod("putBundle", String::class.java, Bundle::class.java)
                    .invoke(builder, LUNA_KEY, payload)
            }
            val patched = builderClass.getMethod("build").invoke(builder)

            sessionClass
                .getMethod("setMetadata", metadataClass)
                .invoke(session, patched)
            Result.OK
        } catch (t: Throwable) {
            android.util.Log.w("CarHomeLyrics", "attach failed", t)
            Result.FAILED
        }
    }

    /**
     * 带重试的注入：audio_service 的 setMetadata 是异步的，切歌瞬间会话里可能
     * 还是上一首。最多重试 [attempts] 次，间隔 [intervalMs]。
     */
    fun attachWithRetry(
        songId: String,
        lrc: String,
        attempts: Int = 4,
        intervalMs: Long = 500L,
        onResult: ((Result) -> Unit)? = null,
    ) {
        val handler = Handler(Looper.getMainLooper())
        var remaining = attempts
        val runnable = object : Runnable {
            override fun run() {
                val result = attach(songId, lrc)
                if (result == Result.OK || result == Result.FAILED || remaining <= 1) {
                    onResult?.invoke(result)
                    return
                }
                remaining -= 1
                handler.postDelayed(this, intervalMs)
            }
        }
        handler.post(runnable)
    }
}
