import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// 「副屏歌词」独立通知。
///
/// 为什么需要它：audio_service 的媒体通知是由 [MediaItem] 生成的，也就是
/// 「通知里带歌词」和「MediaSession 元数据变化」被绑死在一起。车机桌面每
/// 收到一次元数据变化就当成一次换歌，重放一遍入场动画，表现就是每来一行
/// 歌词整页跳一次。
///
/// 这里把歌词从会话元数据里摘出来：播放期间会话元数据冻结（歌名 / 歌手 /
/// 专辑 / 封面都不动），歌词改由这条独立通知下发。通知用固定 id + 极低
/// 优先级 + 静音 + onlyAlertOnce，只改文字，不重建。
class LyricMirrorService {
  LyricMirrorService._();

  static final LyricMirrorService instance = LyricMirrorService._();

  static const int _notificationId = 61001;
  static const String _channelId = 'feiniu_lyric_mirror';
  static const String _channelName = '副屏歌词';
  static const String _channelDesc = '把歌词单独下发，避免刷新媒体会话元数据';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _ready = false;
  String? _lastKey;

  Future<void> _ensureReady() async {
    if (_ready) return;
    _ready = true;
    try {
      const settings = InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      );
      await _plugin.initialize(settings);
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDesc,
          importance: Importance.low,
          playSound: false,
          enableVibration: false,
          showBadge: false,
        ),
      );
      // 通知权限没开的话通知根本不会出现，顺手申请一次（系统已授权则静默）。
      final enabled = await android?.areNotificationsEnabled();
      if (enabled == false) {
        await android?.requestNotificationsPermission();
      }
    } catch (e) {
      debugPrint('[LyricMirror] init failed: $e');
    }
  }

  /// 更新副屏歌词通知。[line] 为空表示这句没有歌词（前奏 / 间奏）。
  Future<void> update({
    required String title,
    required String artist,
    required String line,
    required bool isPlaying,
  }) async {
    if (!Platform.isAndroid) return;
    final trimmed = line.trim();
    final body = trimmed.isEmpty ? (isPlaying ? '♪' : '已暂停') : trimmed;
    final key = '$title|$artist|$body|$isPlaying';
    if (key == _lastKey) return;
    _lastKey = key;
    await _ensureReady();
    try {
      await _plugin.show(
        _notificationId,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: _channelDesc,
            importance: Importance.low,
            priority: Priority.low,
            ongoing: true,
            autoCancel: false,
            onlyAlertOnce: true,
            showWhen: false,
            silent: true,
            playSound: false,
            enableVibration: false,
            category: AndroidNotificationCategory.transport,
            subText: artist.isEmpty ? null : artist,
            styleInformation: BigTextStyleInformation(
              body,
              contentTitle: title,
              summaryText: artist.isEmpty ? null : artist,
            ),
          ),
        ),
      );
    } catch (e) {
      debugPrint('[LyricMirror] show failed: $e');
    }
  }

  Future<void> hide() async {
    _lastKey = null;
    try {
      await _plugin.cancel(_notificationId);
    } catch (_) {}
  }
}
