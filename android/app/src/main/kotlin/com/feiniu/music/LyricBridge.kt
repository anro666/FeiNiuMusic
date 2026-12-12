package com.feiniu.music

/**
 * 副屏歌词窗口的进程内数据桥。
 *
 * 背景：车机桌面（如跑跑桌面）的副屏歌词区只读系统媒体会话元数据，而元数据
 * 每换一句歌词就变一次，车机便会重放一次入场动画（表现为「每句歌词整页跳
 * 一下」）。若冻结元数据，副屏又彻底收不到歌词。
 *
 * 因此副屏歌词改为「由飞牛自己渲染」：本应用新增一个独立的 [LyricWindowActivity]
 * 作为副屏窗口，歌词通过本单例在进程内传递 —— Flutter 侧（MainActivity 的
 * 引擎）经 MethodChannel 写入，窗口 Activity 注册监听后即时刷新，不经过系统
 * 媒体会话，也就不会被车机的入场动画牵连。
 *
 * 线程模型：写入与读取都发生在主线程（MethodChannel 回调、Activity 生命周期），
 * 仍用 synchronized 保护监听器列表，避免异常时序下遍历时增删。
 */
object LyricBridge {

    /** 副屏窗口当前需要展示的一帧内容。 */
    data class State(
        val title: String = "",
        val artist: String = "",
        /** 当前行歌词，空串表示暂无歌词。 */
        val line: String = "",
        /** 上一行（弱化显示）。 */
        val prev: String = "",
        /** 下一行（弱化显示）。 */
        val next: String = "",
        val isPlaying: Boolean = false,
    )

    interface Listener {
        fun onLyric(state: State)
    }

    private val listeners = mutableListOf<Listener>()

    @Volatile
    var state: State = State()
        private set

    /** 注册监听并立刻回调一次当前状态，保证窗口打开即可见。 */
    fun register(listener: Listener) {
        synchronized(listeners) { listeners.add(listener) }
        listener.onLyric(state)
    }

    fun unregister(listener: Listener) {
        synchronized(listeners) { listeners.remove(listener) }
    }

    fun update(next: State) {
        state = next
        val snapshot: List<Listener>
        synchronized(listeners) { snapshot = listeners.toList() }
        snapshot.forEach { it.onLyric(next) }
    }
}
