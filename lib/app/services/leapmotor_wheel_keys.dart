import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../state/settings_notification_state.dart';
import 'player_service.dart';

/// 零跑（Leapmotor）2024 款起车机的方向盘媒体键。
///
/// 车机在按键时发一条广播 `com.leapmotor.steerwheelcontrol.media`，载荷是一个
/// int extra `action`：`1` 上一首、`4` 下一首、`7` 播放/暂停，其它值（音量、
/// 电话）归车机自己，不在这里处理。
///
/// 2024+ 车机上**同一次按键还会产生一条普通 Android 媒体键**（经 MediaSession
/// 到 audio_service，由本 App 自己处理）。两条通道若都响应，一次按键会切两首。
/// 因此判重窗口放在原生侧（350 ms，见 `LeapmotorWheelKeys.kt`）：
///
/// - 广播先到：原生放行后调用本类的 [_onCall]，由本类执行播放控制；
/// - 媒体键先到：本类在 [_claim] 里问原生「这条是不是刚才那条」，
///   返回 false 就整条丢弃。
///
/// 开关默认关闭：非零跑车机用不到，留着常驻接收器只会白耗电。
class LeapmotorWheelKeys {
  LeapmotorWheelKeys._();

  static final LeapmotorWheelKeys instance = LeapmotorWheelKeys._();

  static const MethodChannel _channel = MethodChannel(
    'com.feiniu.music/wheel_keys',
  );

  /// 与 `LeapmotorWheelKeys.kt` 里的常量一致，判重只比较编号。
  static const int _buttonPlayPause = 3;
  static const int _buttonNext = 4;
  static const int _buttonPrevious = 5;

  bool _started = false;

  /// 在 `main()` 里调用一次；非 Android 直接返回。
  void start() {
    if (!Platform.isAndroid || _started) return;
    _started = true;
    _channel.setMethodCallHandler(_onCall);
    MediaNotificationSettings.leapmotorWheel.addListener(_onSettingChanged);
    unawaited(_syncEnabled());
  }

  /// 播放控制是否应当执行。用于 audio_service 的媒体键通路。
  ///
  /// 开关关闭或未启动时恒为 true，不影响任何原有行为。
  Future<bool> _claim(int button) async {
    if (!_started || !MediaNotificationSettings.leapmotorWheel.value) {
      return true;
    }
    try {
      final allowed = await _channel.invokeMethod<bool>('claimAndroidKey', {
        'button': button,
      });
      return allowed ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 媒体键「播放 / 暂停」：与车机广播的 `7` 是同一次物理按键。
  Future<bool> claimPlayPause() => _claim(_buttonPlayPause);

  /// 媒体键「下一首」：与车机广播的 `4` 是同一次物理按键。
  Future<bool> claimNext() => _claim(_buttonNext);

  /// 媒体键「上一首」：与车机广播的 `1` 是同一次物理按键。
  Future<bool> claimPrevious() => _claim(_buttonPrevious);

  Future<dynamic> _onCall(MethodCall call) async {
    if (call.method != 'onWheelKey') return null;
    final args = call.arguments;
    final button = args is Map ? (args['button'] as num?)?.toInt() : null;
    final player = PlayerService.instance;
    switch (button) {
      case _buttonPrevious:
        await player.previous();
      case _buttonNext:
        await player.next();
      case _buttonPlayPause:
        await player.togglePlayPause();
    }
    return null;
  }

  void _onSettingChanged() {
    unawaited(_syncEnabled());
  }

  Future<void> _syncEnabled() async {
    try {
      await _channel.invokeMethod<void>('setEnabled', {
        'enabled': MediaNotificationSettings.leapmotorWheel.value,
      });
    } catch (_) {
      // 通道不可用（非 Android 或被裁剪的构建）时静默忽略。
    }
  }
}
