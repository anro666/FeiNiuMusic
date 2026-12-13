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
  static const String _prefsLeapmotorWheel = 'notification_leapmotor_wheel';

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

  /// 「零跑方向盘控制」：接收车机的方向盘媒体键广播
  /// `com.leapmotor.steerwheelcontrol.media`（`action` 1/4/7 = 上一首 / 下一首 /
  /// 播放暂停）。
  ///
  /// 只对零跑 2024 款起（C10/C11 等）有效：那一代车机不再把方控转成标准媒体键
  /// 送给前台 App，只发这条自家广播；2021–2023 是另一套协议，本项对它无效。
  ///
  /// 这些车机还会把同一次按键再发一条普通媒体键，两条通道在原生侧共用 350 ms
  /// 判重窗口，不会切两首。默认关闭，避免在非零跑设备上常驻广播接收器。
  static final ValueNotifier<bool> leapmotorWheel = ValueNotifier(false);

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
    leapmotorWheel.value = prefs.getBool(_prefsLeapmotorWheel) ?? false;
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

  static Future<void> setLeapmotorWheel(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsLeapmotorWheel, enabled);
    leapmotorWheel.value = enabled;
  }
}
