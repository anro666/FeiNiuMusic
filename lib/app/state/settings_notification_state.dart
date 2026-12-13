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
  static const String _prefsFreezeSessionMetadata =
      'notification_freeze_session_metadata';
  static const String _prefsCarHomeLyrics = 'notification_carhome_lyrics';

  static final ValueNotifier<bool> showLyrics = ValueNotifier(true);
  static final ValueNotifier<bool> showCloseAction = ValueNotifier(true);
  static final ValueNotifier<bool> lyricOnTop = ValueNotifier(false);
  static final ValueNotifier<bool> showFavoriteAction = ValueNotifier(true);
  static final ValueNotifier<bool> carBluetoothLyrics = ValueNotifier(false);

  /// 「副屏歌词防跳」：开启后，播放期间媒体会话元数据完全冻结（歌名 / 歌手 /
  /// 专辑 / 封面都不随歌词变化），歌词改由一条独立通知下发。
  ///
  /// 车机桌面（跑跑桌面等）通常把「元数据变化」当成换歌，会重放一遍入场
  /// 动画，于是每行歌词整页跳一次。冻结元数据能从根上停掉这类跳转；代价
  /// 是若车机桌面只认会话元数据、不读通知，歌词会看不到，此时关掉即可。
  static final ValueNotifier<bool> freezeSessionMetadata =
      ValueNotifier(false);

  /// 「副屏歌词·跑跑协议」：开启后不再把歌词逐行写进会话元数据，而是在切歌时
  /// 把**整首 LRC** 通过跑跑桌面（零跑 carhome）的私有协议写进
  /// `MediaMetadata.extras["com.carhome.media.KUGOU_LYRICS"]`。
  ///
  /// 逆向酷狗 car 定制包后确认：跑跑桌面读这个 Bundle（track_id / format /
  /// content），酷狗正因为整首歌词只在切歌时写一次，播放期间元数据零变化，
  /// 桌面自己按进度滚词，所以不会每句重放入场动画。
  ///
  /// 与 [freezeSessionMetadata] 互斥：开启本项时冻结不再生效。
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
    freezeSessionMetadata.value =
        prefs.getBool(_prefsFreezeSessionMetadata) ?? false;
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

  static Future<void> setFreezeSessionMetadata(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsFreezeSessionMetadata, enabled);
    freezeSessionMetadata.value = enabled;
  }

  static Future<void> setCarHomeLyrics(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsCarHomeLyrics, enabled);
    carHomeLyrics.value = enabled;
  }
}
