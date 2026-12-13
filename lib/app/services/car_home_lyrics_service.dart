import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lyric/core/lyric_model.dart' as fl;

import '../state/settings_notification_state.dart';
import 'lyrics/lyrics_service.dart';
import 'player_service.dart';

/// 跑跑桌面（零跑 carhome）副屏歌词的私有协议推送。
///
/// 逆向酷狗 car 定制包与 BlackBox 容器运行时后确认，副屏歌词来自
/// `MediaMetadata.extras["com.carhome.media.KUGOU_LYRICS"]`，里面是一个
/// Bundle：`track_id` / `format` / `content`（整首 LRC）。酷狗只在**切歌时**
/// 写一次，播放期间元数据零变化，跑跑桌面自己按进度滚词，所以不会每换一句
/// 就整页跳一次；飞牛此前把歌词逐行写进 artist / displaySubtitle，每句都
/// 触发一次元数据变更，桌面当成换歌重放入场动画。
///
/// audio_service 的 Dart → 原生 extras 只支持基本类型（嵌套 Map 会被丢弃），
/// 因此这里只负责把整首 LRC 算好交给原生，由 `CarHomeLyricsBridge.kt` 反射
/// 拿 MediaSession 直接注入。
class CarHomeLyricsService {
  CarHomeLyricsService._();

  static final CarHomeLyricsService instance = CarHomeLyricsService._();

  static const MethodChannel _channel = MethodChannel(
    'com.feiniu.music/lyric_window',
  );

  bool _started = false;
  String? _lastKey;
  Timer? _debounce;

  /// 幂等启动（仅 Android 调用）。
  void start() {
    if (_started) return;
    _started = true;
    LyricsService.instance.snapshot.addListener(_schedule);
    PlayerService.instance.currentSong.addListener(_schedule);
    MediaNotificationSettings.carHomeLyrics.addListener(_schedule);
    _schedule();
  }

  /// 开关切到开启时强制重推一次（开关关闭时不动会话，保持既有行为）。
  void invalidate() {
    _lastKey = null;
    _schedule();
  }

  /// 元数据刚被重新发布（切歌、封面由远程换成本地）后重新注入一次。
  ///
  /// audio_service 每次 setMetadata 都会新建 MediaMetadata 对象，原生侧注入的
  /// 私有 extra 会随之丢失，所以每次真正发布元数据后都要补一次。只有开关
  /// 打开时才动作，播放期间元数据不变则不会触发。
  void reapply() {
    if (!MediaNotificationSettings.carHomeLyrics.value) return;
    _lastKey = null;
    _schedule();
  }

  void _schedule() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), _push);
  }

  Future<void> _push() async {
    if (!MediaNotificationSettings.carHomeLyrics.value) return;
    final song = PlayerService.instance.currentSong.value;
    if (song == null) return;
    final snapshot = LyricsService.instance.snapshot.value;
    // 歌词模型必须属于当前歌曲：切歌瞬间 snapshot 里还是上一首，直接跳过，
    // 等新歌词加载完成后 snapshot 再次变化会重新触发。
    if (snapshot.song?.id != song.id) return;
    final model = snapshot.model;
    if (model == null || model.lines.isEmpty) return;

    final lrc = buildLrc(model);
    if (lrc.isEmpty) return;
    final key = '${song.id}|${lrc.length}|${lrc.hashCode}';
    if (key == _lastKey) return;
    _lastKey = key;
    try {
      // 原生侧带重试：audio_service 的 setMetadata 是异步的，切歌瞬间会话里
      // 可能还是上一首，等它设好再注入。
      await _channel.invokeMethod<String>('setCarHomeLyric', {
        'songId': song.id,
        'lrc': lrc,
      });
    } on MissingPluginException {
      // 非 Android 平台：忽略。
    } catch (_) {
      // 注入失败不影响播放；下次切歌会再试。
    }
  }

  /// 把歌词模型还原成标准 LRC 文本。
  ///
  /// 只保留行时间轴与原文（LRC 没有翻译位）；逐字歌词也退化成按行。
  static String buildLrc(fl.LyricModel model) {
    final buffer = StringBuffer();
    for (final line in model.lines) {
      final text = line.text.trim();
      if (text.isEmpty) continue;
      final ms = line.start.inMilliseconds;
      final minutes = ms ~/ 60000;
      final seconds = (ms % 60000) / 1000.0;
      buffer
        ..write('[${minutes.toString().padLeft(2, '0')}:')
        ..write('${seconds.toStringAsFixed(2).padLeft(5, '0')}]')
        ..writeln(text);
    }
    return buffer.toString();
  }
}
