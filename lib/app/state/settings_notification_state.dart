import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MediaNotificationSettings {
  static const String _prefsShowLyrics = 'notification_show_lyrics';
  static const String _prefsShowCloseAction = 'notification_show_close_action';
  static const String _prefsLyricOnTop = 'notification_lyric_on_top';
  static const String _prefsShowFavoriteAction =
      'notification_show_favorite_action';
  static const String _prefsCarBluetoothLyrics =
      'notification_car_bluetooth_lyrics';
  static const String _prefsCarHomeLyrics = 'notification_carhome_lyrics';

  static final ValueNotifier<bool> showLyrics = ValueNotifier(true);
  static final ValueNotifier<bool> showCloseAction = ValueNotifier(true);
  static final ValueNotifier<bool> lyricOnTop = ValueNotifier(false);
  static final ValueNotifier<bool> showFavoriteAction = ValueNotifier(true);
  static final ValueNotifier<bool> carBluetoothLyrics = ValueNotifier(false);

  /// 「副屏歌词·跑跑桌面协议」：不再把歌词逐行写进会话元数据，而是把**整首
  /// LRC**（`[mm:ss.SSS]歌词`，含翻译）一次性写进
  /// `MediaMetadata.extras["android.media.metadata.LYRIC"]`。
  ///
  /// 逆向酷狗车机包（`PlayerHub.updateSessionLyrics`）确认：跑跑桌面从会话
  /// 元数据的这个 extra 读整首歌词，自己按时间轴滚动；酷狗正是因为整首歌词
  /// 只在加载完成时写一次、播放期间 title/artist/album/封面完全不变，所以
  /// 不会每行歌词重放一次入场动画。飞牛默认把歌词逐行写进 title / artist /
  /// displaySubtitle，每句都是一次元数据变更，桌面当成换歌，于是整页跳。
  static final ValueNotifier<bool> carHomeLyrics = ValueNotifier(false);

  static Future<void>? _loading;

  static Future<void> ensureLoaded() => _loading ??= _doLoad();

  static Future<void> _doLoad() async {
    final prefs = await SharedPreferences.getInstance();
    showLyrics.value = prefs.getBool(_prefsShowLyrics) ?? true;
    showCloseAction.value = prefs.getBool(_prefsShowCloseAction) ?? true;
    lyricOnTop.value = prefs.getBool(_prefsLyricOnTop) ?? false;
    showFavoriteAction.value = prefs.getBool(_prefsShowFavoriteAction) ?? true;
    carBluetoothLyrics.value =
        prefs.getBool(_prefsCarBluetoothLyrics) ?? false;
    carHomeLyrics.value = prefs.getBool(_prefsCarHomeLyrics) ?? false;
  }

  static Future<void> setShowLyrics(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsShowLyrics, enabled);
    showLyrics.value = enabled;
  }

  static Future<void> setShowCloseAction(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsShowCloseAction, enabled);
    showCloseAction.value = enabled;
  }

  static Future<void> setLyricOnTop(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsLyricOnTop, enabled);
    lyricOnTop.value = enabled;
  }

  static Future<void> setShowFavoriteAction(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsShowFavoriteAction, enabled);
    showFavoriteAction.value = enabled;
  }

  static Future<void> setCarBluetoothLyrics(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsCarBluetoothLyrics, enabled);
    carBluetoothLyrics.value = enabled;
  }

  static Future<void> setCarHomeLyrics(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsCarHomeLyrics, enabled);
    carHomeLyrics.value = enabled;
  }
}
