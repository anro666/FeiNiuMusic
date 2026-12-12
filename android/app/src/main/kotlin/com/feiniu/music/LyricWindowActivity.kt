package com.feiniu.music

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 副屏歌词窗口（对齐酷狗 `com.kugoumusic.car.LyricActivity` 的做法）。
 *
 * 为什么需要它：车机桌面（跑跑桌面等）的副屏歌词区只读系统媒体会话元数据，
 * 元数据每换一句歌词就变一次，车机便会重放一次入场动画 —— 表现就是「每推一句
 * 歌词整页跳一下」。冻结元数据能止跳，但副屏同时也拿不到歌词。
 *
 * 这个 Activity 是「第二个 launcher 图标」，被车机副屏作为独立窗口拉起后，
 * 由飞牛自己渲染歌词，完全不经过系统媒体会话，因此既不会跳、也能正常滚动。
 * 歌词数据来自进程内单例 [LyricBridge]（Flutter 侧经 MethodChannel 写入），
 * 不依赖第二个 Flutter 引擎。
 */
class LyricWindowActivity : Activity(), LyricBridge.Listener {

    companion object {
        /** 窗口是否在前台，供 Flutter 侧判断推送节奏。 */
        @Volatile
        var isOpen: Boolean = false
            private set
    }

    private lateinit var titleView: TextView
    private lateinit var prevView: TextView
    private lateinit var lineView: TextView
    private lateinit var nextView: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 副屏歌词要长期常亮显示，不能被系统息屏打断。
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContentView(buildRoot())
        LyricBridge.register(this)
    }

    override fun onStart() {
        super.onStart()
        isOpen = true
    }

    override fun onStop() {
        isOpen = false
        super.onStop()
    }

    override fun onDestroy() {
        LyricBridge.unregister(this)
        super.onDestroy()
    }

    // ---------------------------------------------------------------- UI

    private fun buildRoot(): View {
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }

        // 字号跟随窗口宽度，兼容车机副屏（常见 1280x720）与手机预览。
        val widthDp = resources.displayMetrics.widthPixels / resources.displayMetrics.density
        val lineSize = (widthDp / 18f).coerceIn(24f, 44f)
        val nearSize = (lineSize * 0.55f).coerceIn(14f, 26f)

        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(40), dp(24), dp(40), dp(24))
        }
        root.addView(
            column,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )

        titleView = TextView(this).apply {
            setTextColor(0x66FFFFFF)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            text = "副屏歌词 · 请在飞牛音乐中开始播放"
        }
        column.addView(titleView, matchWidth())

        prevView = TextView(this).apply {
            setTextColor(0x38FFFFFF)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, nearSize)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        column.addView(prevView, matchWidth(topMargin = 28))

        lineView = TextView(this).apply {
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, lineSize)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            gravity = Gravity.CENTER
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            text = "♪ 暂无歌词"
            setTextColor(0x80FFFFFF.toInt())
        }
        column.addView(lineView, matchWidth(topMargin = 12))

        nextView = TextView(this).apply {
            setTextColor(0x70FFFFFF)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, nearSize)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        column.addView(nextView, matchWidth(topMargin = 14))

        // 右上角关闭：副屏窗口没有系统导航栏，必须自带退出入口。
        val close = TextView(this).apply {
            text = "✕"
            setTextColor(0x59FFFFFF)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
            gravity = Gravity.CENTER
            setPadding(dp(14), dp(10), dp(14), dp(10))
            setOnClickListener { finish() }
        }
        root.addView(
            close,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.END
            ).apply {
                topMargin = dp(8)
                rightMargin = dp(8)
            }
        )

        return root
    }

    private fun matchWidth(topMargin: Int = 0): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { this.topMargin = dp(topMargin) }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()

    // ------------------------------------------------------------ 数据刷新

    override fun onLyric(state: LyricBridge.State) {
        runOnUiThread {
            val hasSong = state.title.isNotEmpty()
            titleView.text = if (hasSong) {
                if (state.artist.isEmpty()) state.title else "${state.title} · ${state.artist}"
            } else {
                "副屏歌词 · 请在飞牛音乐中开始播放"
            }

            val line = state.line.trim()
            if (line.isEmpty()) {
                lineView.text = if (hasSong) "♪" else "♪ 等待播放…"
                lineView.setTextColor(0x66FFFFFF)
            } else {
                lineView.text = line
                lineView.setTextColor(Color.WHITE)
            }
            // 暂停时整体压暗，避免误以为在播放。
            lineView.alpha = if (state.isPlaying) 1f else 0.55f
            prevView.alpha = if (state.isPlaying) 1f else 0.4f
            nextView.alpha = if (state.isPlaying) 1f else 0.4f

            prevView.text = state.prev.trim()
            nextView.text = state.next.trim()
        }
    }
}
