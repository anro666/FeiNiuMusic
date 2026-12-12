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
  static const String _prefsCarLyricsKeepCover =
      'notification_car_lyrics_keep_cover';

  static final ValueNotifier<bool> showLyrics = ValueNotifier(true);
  static final ValueNotifier<bool> showCloseAction = ValueNotifier(true);
  static final ValueNotifier<bool> lyricOnTop = ValueNotifier(false);
  static final ValueNotifier<bool> showFavoriteAction = ValueNotifier(true);
  static final ValueNotifier<bool> carBluetoothLyrics = ValueNotifier(false);

  /// 车载歌词刷新时是否复用同一份封面：开启后，仅歌词行变化的元数据更新
  /// 不再携带封面（artUri / artHeaders 置空），避免车机把每次歌词刷新当成
  /// 「歌曲信息变了」而重新加载并重绘专辑封面。默认开启。
  static final ValueNotifier<bool> carLyricsKeepCover = ValueNotifier(true);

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
    carLyricsKeepCover.value =
        prefs.getBool(_prefsCarLyricsKeepCover) ?? true;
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

  static Future<void> setCarLyricsKeepCover(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsCarLyricsKeepCover, enabled);
    carLyricsKeepCover.value = enabled;
  }
}
