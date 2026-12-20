# 第三方代码来源

本文件记录本项目**使用 / 改写自第三方**的代码，用于履行署名与许可要求。
（仅引用接口文档、未使用其代码的部分不在此列，另见各功能说明。）

---

## 一、零跑车机方向盘控制（零跑 2024 款起）

| 项 | 内容 |
|---|---|
| 来源仓库 | [Wh1t3co1azZ/DiPlay-Leapmotor](https://github.com/Wh1t3co1azZ/DiPlay-Leapmotor)，分支 `leapmotor-24-27` |
| 原始文件 | `common/src/main/java/com/shilapi/xcertplay/Leapmotor24WheelKeys.kt` |
| 上游基线 | 该分支是 [shihabal3amri/DiPlay](https://github.com/shihabal3amri/DiPlay) `v0.2.20` 的镜像 + 零跑适配补丁 |
| 原许可 | **GNU GPL v3.0**（该仓库 `LICENSE`，未作修改） |
| 版权归属 | 零跑适配部分 © Wh1t3co1azZ；DiPlay 本体 © shihabal3amri 及贡献者 |
| 本项目文件 | `android/app/src/main/kotlin/com/feiniu/music/LeapmotorWheelKeys.kt`（改写） |
| | `lib/app/services/leapmotor_wheel_keys.dart`（本项目原创，无上游代码） |

### 沿用自原实现的部分

- 广播 action `com.leapmotor.steerwheelcontrol.media`、int extra `action`、`1 / 4 / 7` → 上一首 / 下一首 / 播放暂停 的映射；
- **350 ms 去重窗口**的判重策略：以「同按钮 + 时间差」合并车机广播与系统媒体键两条通道；
- 动态注册接收器并声明 `RECEIVER_EXPORTED` 的处理（该广播来自车机控制服务，未必是特权 UID）；
- `goAsync()` + 主线程解析的接收器写法。

### 本项目做的改动

| 上游实现 | 本项目 |
|---|---|
| 按键交给 `CarPlayController.sendMediaButton()` / `CarPlayMediaButton` 常量 | 改为经 `MethodChannel("com.feiniu.music/wheel_keys")` 下发，由 Dart 调用 `PlayerService` |
| `Leapmotor24Settings` 三档来源（`auto` / `factory` / `android`）+ 独立 SharedPreferences | 简化为单一布尔开关，prefs key `notification_leapmotor_wheel`；开关关闭即注销接收器 |
| `Leapmotor24ConfigReceiver`（adb 切换来源、触发车辆读取） | 未采用 |
| `onDiagnostic` 诊断回调 | 未采用，直接写 Logcat（tag `FeiNiuLeapWheel`） |
| `CarPlayVideo.onMediaKey` 分支（车机视频接管屏幕时改派按键） | 未采用 |
| `Leapmotor24CarData`（车速 / 挡位只读探测） | 未采用，本项目不读取任何车辆数据 |
| 会话建立时挂载 / 销毁时卸载（绑 CarPlay 会话生命周期） | 改为按用户开关注册，Activity 销毁不注销（后台播放仍需方控） |

### 许可说明

上游 `Leapmotor24WheelKeys.kt` 以 **GPL-3.0** 发布。本项目中改写后的
`LeapmotorWheelKeys.kt` 是它的**衍生作品**，因此同样按 **GPL-3.0** 提供：

- 再分发本项目（或其中包含该文件的部分）时，请保留本文件的署名与许可信息；
- 按 GPL-3.0 要求提供对应源码；
- 与之对接的 `leapmotor_wheel_keys.dart`、`MainActivity.kt` 中的通道注册、
  设置项等为本项目原创代码，不含上游代码。

> 本项目其余部分与本文件所述代码相互独立，各自的授权情况以仓库实际声明为准。

### 未包含

这段实现**不含**上游仓库的任何资源、固件或认证文件（无图标、无
`offline-mfi` 身份文件、无二进制、无零跑私有库）。

---

## 二、其他来源

音乐数据匹配 / 歌词格式、后端数据源搜索、焦点通知与灵动岛等第三方来源，
见 [README.md](README.md) 的「开源协议」与「致谢」两节。
