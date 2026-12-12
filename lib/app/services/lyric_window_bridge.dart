import 'dart:async';

import 'package:flutter/services.dart';

import 'lyrics/lyrics_service.dart';
import 'player_service.dart';

/// 副屏歌词窗口桥。
///
/// 车机桌面（跑跑桌面等）的副屏歌词区只读系统媒体会话元数据，而元数据每换
/// 一句歌词就变一次，车机便会重放一次入场动画 —— 表现就是「每推一句歌词整页
/// 跳一下」。冻结元数据能止跳，但副屏同时也拿不到歌词（卡住 / 消失）。
///
/// 因此副屏歌词改由飞牛自己渲染：Android 侧新增独立窗口
/// `LyricWindowActivity`（对齐酷狗 car 版 `LyricActivity` 的做法，在桌面 /
/// 车机应用列表里显示为「副屏歌词」图标）。本类把当前行、上下行与播放状态经
/// MethodChannel 推给原生窗口，整条链路不经过媒体会话，既不会跳、也能正常
/// 滚动。
class LyricWindowBridge {
  LyricWindowBridge._();

  static final LyricWindowBridge instance = LyricWindowBridge._();

  static const MethodChannel _channel = MethodChannel(
    'com.feiniu.music/lyric_window',
  );

  bool _started = false;
  Timer? _pushTimer;
  String? _lastPayload;

  /// 幂等启动：重复调用不会重复注册监听。
  void start() {
    if (_started) return;
    _started = true;
    final lyrics = LyricsService.instance;
    final player = PlayerService.instance;
    lyrics.currentLineText.addListener(_schedulePush);
    lyrics.controller.lyricNotifier.addListener(_schedulePush);
    lyrics.controller.activeIndexNotifiter.addListener(_schedulePush);
    player.currentSong.addListener(_schedulePush);
    player.isPlaying.addListener(_schedulePush);
    _schedulePush();
  }

  /// 拉起副屏歌词窗口（设置页「预览」用）。失败静默：非 Android 平台没有该窗口。
  Future<void> open() async {
    try {
      await _channel.invokeMethod<void>('open');
    } catch (_) {
      // 忽略：非 Android / 通道未注册。
    }
  }

  void _schedulePush() {
    // 一次切歌会连续触发多个监听（歌曲 / 歌词模型 / 行索引），合并成一次推送。
    _pushTimer?.cancel();
    _pushTimer = Timer(const Duration(milliseconds: 40), _push);
  }

  Future<void> _push() async {
    final lyrics = LyricsService.instance;
    final player = PlayerService.instance;
    final song = player.currentSong.value;
    final model = lyrics.controller.lyricNotifier.value;
    final index = lyrics.controller.activeIndexNotifiter.value;

    var prev = '';
    var next = '';
    if (model != null && model.lines.isNotEmpty) {
      if (index - 1 >= 0 && index - 1 < model.lines.length) {
        prev = model.lines[index - 1].text.trim();
      }
      if (index + 1 >= 0 && index + 1 < model.lines.length) {
        next = model.lines[index + 1].text.trim();
      }
    }

    final payload = <String, Object?>{
      'title': song?.title ?? '',
      'artist': song?.artistDisplayName ?? '',
      'line': lyrics.currentLineText.value ?? '',
      'prev': prev,
      'next': next,
      'isPlaying': player.isPlaying.value,
    };
    final key = payload.values.map((value) => value?.toString() ?? '').join(
      '\u0001',
    );
    if (key == _lastPayload) return;
    _lastPayload = key;
    try {
      await _channel.invokeMethod<void>('update', payload);
    } on MissingPluginException {
      // 非 Android 平台或原生侧尚未注册：静默忽略。
    } catch (_) {
      // 窗口未打开 / 通道已销毁：不影响播放。
    }
  }
}
