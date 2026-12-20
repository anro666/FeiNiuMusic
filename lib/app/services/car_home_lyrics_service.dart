import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_lyric/core/lyric_model.dart' as fl;

import '../state/settings_notification_state.dart';
import 'lyrics/lyrics_service.dart';
import 'player_service.dart';

/// 跑跑桌面（零跑 carhome）副屏歌词：整首 LRC 一次性写进会话元数据 extras。
///
/// 逆向酷狗车机定制包（`com.kugoumusic.car.player.PlayerHub.updateSessionLyrics`）
/// 后确认，跑跑系车机读的是 **MediaMetadata.extras 里的普通字符串**：
///
/// ```
/// extras["android.media.metadata.LYRIC"]     = 整首 LRC（[mm:ss.SSS]歌词）
/// extras["com.paopao.music.KRC_LYRIC"]      = 整首 KRC（逐字，可选）
/// ```
///
/// 酷狗只在**歌词加载完成时**写一次，之后整首歌播放期间元数据零变化，桌面自己
/// 按时间轴滚词；飞牛此前把歌词逐行写进 title / artist / displaySubtitle，每换
/// 一句就是一次元数据变更，桌面当成换歌重放入场动画，于是整页跳一次。
///
/// 这里只负责算出「当前歌曲的整首 LRC」，交给 [MediaNotificationService] 塞进
/// MediaItem.extras。audio_service 的 extras 支持 String，因此不需要任何原生
/// 反射注入。
class CarHomeLyricsService {
  CarHomeLyricsService._();

  static final CarHomeLyricsService instance = CarHomeLyricsService._();

  /// 当前歌曲的整首 LRC；null 表示「没有可用的歌词」（未开开关 / 歌词未加载 /
  /// 纯音乐）。只在切歌或歌词加载完成时变化，播放期间保持恒定。
  final ValueNotifier<String?> lrc = ValueNotifier<String?>(null);

  bool _started = false;
  String? _lrcSongId;
  String? _lastLrc;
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

  /// 开关切换 / 设置页手动刷新：丢掉缓存重算一次。
  void invalidate() {
    _lastLrc = null;
    _schedule();
  }

  /// 前台从后台恢复等场景，重算一次（幂等，内容没变不会触发通知）。
  void refresh() => _schedule();

  void _schedule() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), _refresh);
  }

  void _refresh() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (!MediaNotificationSettings.carHomeLyrics.value) {
      _publish(null, null);
      return;
    }
    final song = PlayerService.instance.currentSong.value;
    if (song == null) {
      _publish(null, null);
      return;
    }
    final snapshot = LyricsService.instance.snapshot.value;
    // 切歌瞬间 snapshot 还是上一首：先清空，避免新歌短暂挂着旧歌词。
    if (snapshot.song?.id != song.id) {
      if (_lrcSongId != song.id) _publish(null, song.id);
      return;
    }
    final model = snapshot.model;
    if (model == null || model.lines.isEmpty) {
      _publish(null, song.id);
      return;
    }
    final text = buildLrc(model);
    if (text.isEmpty) {
      _publish(null, song.id);
      return;
    }
    _publish(text, song.id);
  }

  void _publish(String? value, String? songId) {
    _lrcSongId = songId;
    if (value == _lastLrc) return;
    _lastLrc = value;
    lrc.value = value;
  }

  /// 把歌词模型还原成酷狗同款 LRC 文本。
  ///
  /// 完全对齐 `LyricsParser.toLrc` 的行为：过滤时间轴为负与空白行、按时间排序、
  /// 时间格式 `[mm:ss.SSS]`、行文本内的换行压成空格、行间用 `\n` 连接。
  /// 翻译行有内容时拼在原文后面（与酷狗的 merge 结果一致）。
  static String buildLrc(fl.LyricModel model) {
    final entries = <({int ms, String text})>[];
    for (final line in model.lines) {
      final ms = line.start.inMilliseconds;
      if (ms < 0) continue;
      var text = line.text.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
      final translation = line.translation?.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
      if (translation != null && translation.isNotEmpty && translation != text) {
        text = text.isEmpty ? translation : '$text $translation';
      }
      if (text.isEmpty) continue;
      entries.add((ms: ms, text: text));
    }
    if (entries.isEmpty) return '';
    entries.sort((a, b) => a.ms.compareTo(b.ms));
    final buffer = StringBuffer();
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final minutes = e.ms ~/ 60000;
      final seconds = (e.ms % 60000) ~/ 1000;
      final millis = e.ms % 1000;
      if (i > 0) buffer.write('\n');
      buffer
        ..write('[')
        ..write(minutes.toString().padLeft(2, '0'))
        ..write(':')
        ..write(seconds.toString().padLeft(2, '0'))
        ..write('.')
        ..write(millis.toString().padLeft(3, '0'))
        ..write(']')
        ..write(e.text);
    }
    return buffer.toString();
  }
}
