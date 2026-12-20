# 车机方向盘控制（零跑 2024 款起）

> 适用：飞牛音乐 Android 版，**直接安装在车机系统里**时
> 不适用：装在第三方桌面容器（如跑跑桌面）里、零跑 2021–2023 款、非零跑车机
>
> 协议来源见文末「来源与许可」。本文结构参考了 DiPlay-Leapmotor 仓库对零跑
> 2024+ 方控的说明（`docs/LEAPMOTOR24.md` 第三节），补丁内容为本项目自己的实现。

## 一、为什么零跑需要单独做方控

标准 Android 的做法是：方向盘按键由车机转成 `KeyEvent`（`KEYCODE_MEDIA_NEXT`
等）投给当前 `MediaSession`，播放器只要实现 `audio_service` 就能自动响应。

零跑从 2024 款起换了车机架构，不再走这条路：方向盘媒体键只发一条**车机自家的广播**，
不保证转成系统媒体键。于是普通音乐 App 装上去，方向盘完全没反应 —— 飞牛在
24 款 C11 上就是这个表现。

这条广播照收即可，代价很小；真正麻烦的是下一节的「一次按键来两遍」。

## 二、协议

```
action : com.leapmotor.steerwheelcontrol.media
extra  : action (int)
```

| `action` 取值 | 含义 | 本项目的动作 |
|---|---|---|
| `1` | 上一首 | `PlayerService.previous()` |
| `4` | 下一首 | `PlayerService.next()` |
| `7` | 播放 / 暂停 | `PlayerService.togglePlayPause()` |
| 其它 | 音量、电话等 | 忽略，归车机自己处理 |

接收方式：**动态注册** `BroadcastReceiver`（不是清单静态注册）。Android 13 起
动态注册必须显式声明导出标志，这里用 `Context.RECEIVER_EXPORTED` —— 这条广播来自
车机自己的控制服务，不保证是特权 UID，不导出就收不到。

## 三、一次按键来两遍：判重是必须的

2024+ 车机上，同一次物理按键会产生**两条**事件：

1. 车机广播 `com.leapmotor.steerwheelcontrol.media`（上一节）；
2. 一条普通的 Android 媒体键 `KeyEvent`，经 `MediaSession` 到达 `audio_service`。

两条都响应就会「一次切两首」或「暂停后立刻又播放」。因此两条通道共用一个
**350 ms 判重窗口**，先到者放行，窗口内同按钮的第二条丢弃。

窗口比 2021–2023 款那套（250 ms）宽，原因是两条路径的时延差（车机广播要过一圈
车端）比单通道内部的抖动大得多。

判重状态**只放在原生侧一份**，Dart 侧不另存：如果两边各记一份，互相不知道，
反而会漏判。所以：

```
广播到达  → LeapmotorWheelKeys.claim() 放行 → MethodChannel 通知 Dart 执行
媒体键到达 → Dart 调 claimAndroidKey() 询问 → 返回 false 则整条丢弃
```

## 四、代码位置与调用链

| 文件 | 职责 |
|---|---|
| `android/app/src/main/kotlin/com/feiniu/music/LeapmotorWheelKeys.kt` | 广播接收器、`action` 解析、350 ms 判重、通过通道下发 |
| `android/app/src/main/kotlin/com/feiniu/music/MainActivity.kt` | 注册通道 `com.feiniu.music/wheel_keys`（`setEnabled` / `claimAndroidKey`） |
| `lib/app/services/leapmotor_wheel_keys.dart` | 收按键 → 调播放控制；给媒体键通路提供 `claimPlayPause / claimNext / claimPrevious` |
| `lib/app/services/media_notification_service.dart` | `play` / `pause` / `skipToNext` / `skipToPrevious` 首行判重，重复直接 return |
| `lib/app/state/settings_notification_state.dart` | 开关 `leapmotorWheel`（prefs key `notification_leapmotor_wheel`） |
| `lib/main.dart` | Android 启动时读设置后 `LeapmotorWheelKeys.instance.start()` |

生命周期：接收器在 `configureFlutterEngine` 时按开关注册，**Activity 销毁不注销**
（音乐要继续后台播放，方向盘仍要能用）；Flutter 引擎重建时只换通道引用。
开关关闭时立刻注销，不留后台接收器。

## 五、开关与默认值

设置 → 播放器控制 → 车机方向盘 → 「零跑方向盘控制（2024 款起）」。

**默认关闭。** 原因：

- 非零跑车机用不到，常驻广播接收器只会白耗电；
- 装在跑跑桌面等第三方容器里的飞牛**不要打开**：那一层的方控由桌面接管，
  打开只会和桌面抢同一条广播。

判重的开关语义是「关闭时恒放行」：开关关着，`play` / `pause` / 切歌的行为与
原版完全一致，不受任何影响。

## 六、怎么验证

实车按方向盘的上/下一首、播放暂停，每个按键应只响应一次。

有电脑时看日志（tag `FeiNiuLeapWheel`）：

```
listening on com.leapmotor.steerwheelcontrol.media registered=true   ← 注册成功
claim route=factory button=4                                        ← 广播放行
duplicate suppressed route=android button=4                         ← 系统媒体键被去重
ignored action=xx                                                   ← 音量等非媒体键，正确忽略
```

也可以手动发一条广播验证（不按方向盘）：

```bash
adb shell am broadcast -a com.leapmotor.steerwheelcontrol.media --ei action 4   # 下一首
adb shell am broadcast -a com.leapmotor.steerwheelcontrol.media --ei action 7   # 播放/暂停
```

## 七、已知限制

| 限制 | 说明 |
|---|---|
| 需要进程存活 | 接收器是动态注册，App 没在跑就收不到（此时也没有播放，可以接受） |
| 仅 2024–2027 款 | 2021–2023 是另一套协议（4 类通道 × 38 个 action），本文的实现对它无效，按键无反应 |
| 容器安装不适用 | 装在跑跑桌面等第三方桌面里时，方控由桌面接管，本开关不要打开 |
| 若出现「一次切两首」 | 两条事件间隔超过了 350 ms，把 `LeapmotorWheelKeys.DUPLICATE_WINDOW_MILLIS` 调到 `500L` 重新打包即可 |

## 八、来源与许可

- 本功能**改写自** [Wh1t3co1azZ/DiPlay-Leapmotor](https://github.com/Wh1t3co1azZ/DiPlay-Leapmotor)
  的 `leapmotor-24-27` 分支（GPL-3.0，版权归其作者），原件为
  `common/src/main/java/com/shilapi/xcertplay/Leapmotor24WheelKeys.kt`。
  该仓库本身是 [shihabal3amri/DiPlay](https://github.com/shihabal3amri/DiPlay)
  `v0.2.20` 的镜像加零跑适配补丁。
- 沿用：广播 action 与 `1 / 4 / 7` 映射、350 ms 双通道判重策略、
  动态注册 + `RECEIVER_EXPORTED`、`goAsync()` 接收器写法。
- 改动：CarPlay 通路 → `audio_service` + `MethodChannel`；三档 `wheel_source`
  → 单一开关；去掉 adb 配置入口、`CarPlayVideo` 分支、车辆数据读取。
- 因此 `LeapmotorWheelKeys.kt` 作为衍生作品按 **GPL-3.0** 提供；完整的来源、
  改动清单与许可要求见仓库根目录 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。
- 本实现不含上游任何资源、固件、认证文件或零跑私有库。
