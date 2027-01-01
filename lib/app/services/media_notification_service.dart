import 'dart:async';
import 'dart:io' as io;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/lyrics/lyrics_service.dart';
import '../services/feiniu/api_client.dart';
import '../services/feiniu/api_models.dart';
import '../services/feiniu/favorite_service.dart';
import '../services/feiniu/track_service.dart';
import '../state/song_state.dart';
import '../state/settings_state.dart';
import 'android_platform_service.dart';
import 'car_home_lyrics_service.dart';
import 'cover_local_cache.dart';
import 'leapmotor_wheel_keys.dart';
import 'media_notification_metadata.dart';
import 'media_session_position.dart';
import 'player_service.dart';

class MediaNotificationService {
  static AudioHandler? _audioHandler;
  static VoidCallback? _initListener;
  static bool _initStarted = false;

  /// AudioService.init 单次握手超时。Android Auto 场景下 configure 存在竞态
  /// （后台引擎先绑定 MediaBrowserService 时，configureResult 可能永远等不到
  /// onServiceConnected），挂起会让启动界面卡死、车机浏览转圈。超时后按
  /// [_retryAfter] 自动重试——竞态在首次连接完成后重试通常立即成功。
  static const Duration _initTimeout = Duration(seconds: 10);
  static const Duration _retryAfter = Duration(seconds: 3);
  static int _initAttempts = 0;
  static Timer? _retryTimer;

  static Future<void> init({bool force = false}) async {
    // Android 走 MediaSession / 通知栏，iOS/macOS 走 MPNowPlayingInfoCenter；
    // 其他平台没有 audio_service 原生实现，播放本身不依赖它。
    if (!io.Platform.isAndroid && !io.Platform.isIOS && !io.Platform.isMacOS) {
      return;
    }
    if (_audioHandler != null || _initStarted) return;
    await MediaNotificationSettings.ensureLoaded();
    final player = PlayerService.instance;
    final snap = player.snapshot.value;
    if (!force && snap.song == null && !snap.isPlaying) {
      // Android Auto / 系统媒体中心通过 MediaBrowserService 发现应用；
      // iOS/macOS 也应提前建立 AudioHandler，首次播放时才能立即把媒体信息
      // 发布到 MPNowPlayingInfoCenter。
      // 即使当前没有播放内容也要注册 MediaSession，否则首次连接车机时
      // 启动器里看不到本应用（要等用户手动播一首歌才会出现）。
      // 其他平台保持原有延迟注册行为。
      if (io.Platform.isAndroid || io.Platform.isIOS || io.Platform.isMacOS) {
        try {
          await _initHandler();
        } catch (e) {
          _debugLog('eager init failed, will retry on first play: $e');
        }
      }
      if (_initListener == null) {
        _initListener = () {
          final current = player.snapshot.value;
          if (current.song == null && !current.isPlaying) return;
          if (_initListener != null) {
            player.snapshot.removeListener(_initListener!);
            _initListener = null;
          }
          init(force: true);
        };
        player.snapshot.addListener(_initListener!);
      }
      return;
    }
    await _initHandler();
  }

  static Future<void> _initHandler() async {
    if (_audioHandler != null || _initStarted) return;
    _initStarted = true;
    _retryTimer?.cancel();
    _debugLog('init start (attempt ${_initAttempts + 1})');
    try {
      // 竞态兜底：AudioService.init 在 Android Auto 后台引擎场景可能挂起
      // （configure 等不到 onServiceConnected）。加超时避免启动界面/车机
      // 被永久卡死；失败进入 _scheduleRetry。
      _audioHandler = await AudioService.init(
        builder: () => _FeiNiuAudioHandler(PlayerService.instance),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.feiniu.music.playback',
          androidNotificationChannelName: '音乐播放',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
          androidShowNotificationBadge: false,
          androidBrowsableRootExtras: <String, dynamic>{
            AndroidContentStyle.supportedKey: true,
            AndroidContentStyle.browsableHintKey:
                AndroidContentStyle.listItemHintValue,
          },
        ),
      ).timeout(_initTimeout);
      _initAttempts = 0;
      _debugLog('init completed');
    } catch (e) {
      _debugLog('AudioService.init failed/timeout: $e');
      _scheduleRetry();
    } finally {
      _initStarted = false;
    }
  }

  /// 定时重试。竞态在连接建立后重试通常立即成功；最多重试若干次避免无限循环。
  static void _scheduleRetry() {
    if (_initAttempts >= 5) {
      _debugLog('give up init after $_initAttempts attempts');
      return;
    }
    _initAttempts++;
    _retryTimer?.cancel();
    _retryTimer = Timer(_retryAfter, () {
      unawaited(_initHandler());
    });
  }

  static void _debugLog(String message) {
    debugPrint('[MediaNotification] $message');
  }
}

class _FeiNiuAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  final PlayerService player;
  static const String _actionCloseApp = 'close_app';
  static const String _actionFavorite = 'favorite';
  String? _currentLyricLine;
  String? _lastSongId;
  bool _isFavorite = false;
  String? _lastQueueKey;
  List<SongEntity>? _lastQueueSource;
  Uri? _lastQueueCoverUri;
  List<String> _publishedQueueIds = const <String>[];
  String? _roamQueueAnchorId;
  List<SongEntity>? _stableRoamQueue;
  String? _lastMediaItemKey;
  String? _lastPlaybackStateKey;

  /// 跑跑桌面协议：队列逐曲本地封面缓存（song.id → content:///file:// URI）。
  /// 桌面加载队列封面不带认证头（HttpURLConnection 直连），远程 URL 读不了；
  /// 只有本地落盘的封面（自家 FileProvider 的 content:// 或 file://）才能
  /// 被 [com.carhome.media.x.f] 的 ContentResolver 分支读取。
  final Map<String, Uri> _queueCoverArtUris = <String, Uri>{};

  /// 本会话内解析失败（离线/NAS 不在）的歌曲，避免每次快照都重试。
  final Set<String> _queueCoverFailedIds = <String>{};
  Future<void>? _queueCoverWarmFuture;

  /// 歌词行合并定时器：连续歌词行（逐字歌词、快速切行）合并成一次发布，
  /// 避免把车机刷成连帧。尾随触发，保证最后一行不会丢。
  Timer? _lyricPublishTimer;

  /// 已合并、尚未发布的歌词行。发布时才写入 [_currentLyricLine]，这样
  /// 播放进度快照触发的 [_syncMediaItem] 不会抢先把新歌词发出去。
  String? _pendingLyricLine;
  static const Duration _lyricPublishDebounce = Duration(milliseconds: 250);

  /// 播放状态心跳：只在「播放中」定时补发一次播放状态，用来兜底校正外推
  /// 出来的进度（见 [mediaSessionPositionDrifted] 的常规判定）。暂停/停止
  /// 立刻停表，待机时完全不发事件。
  Timer? _playbackHeartbeatTimer;
  static const Duration _playbackHeartbeatInterval = Duration(seconds: 10);

  /// 上一次发布播放状态时的进度与时刻，供 [mediaSessionPositionDrifted]
  /// 判断「用户拖动进度条」这类外推算不出来的跳变。
  Duration? _lastSentPosition;
  DateTime? _lastSentAt;
  bool _supportsCustomActions = true;
  bool _notificationPermissionRequested = false;

  // 封面本地缓存
  String? _coverDirPath;
  String? _lastCoverId;
  Uri? _cachedCoverUri;

  /// 当前曲目封面本地文件路径。当前曲目的 Metadata 用 `file://` 指向它
  /// （对齐 NagoMusic 实机验证方案），audio_service 按 artCacheFile 让原生
  /// 侧内嵌 ALBUM_ART Bitmap；妙播媒体卡片读内嵌 Bitmap 显示封面。
  String? _cachedCoverPath;

  /// 切歌时是否正在解析当前歌曲封面。解析期间抑制 [_syncMediaItem]，
  /// 避免把「无 Bitmap」的 Metadata 先发布给系统（HyperOS 妙播卡片一旦
  /// 以无封面状态渲染，后续 artUri 更新不会刷新）。
  bool _coverResolving = false;

  /// 切歌时等待封面解析的最大时长。缓存命中是瞬时操作；超时后回退远程
  /// URL 兜底，避免封面下载拖慢媒体卡片的标题/歌手显示。
  static const Duration _coverResolveTimeout = Duration(seconds: 2);

  /// 媒体会话封面下载尺寸。120px 会被小米图像管线判为「small resolution」
  /// （日志：JpegXmCodec::isSupported returns false for small resolution），
  /// 妙播媒体卡片不渲染。用 512px 内嵌 Bitmap（客户端按需缩放）并作为
  /// ALBUM_ART_URI 指向的较大版本。
  static const int _systemCoverSize = FeiNiuApiClient.coverRequestSize;

  final Map<String, _CarBrowseSong> _browseSongs = <String, _CarBrowseSong>{};
  Future<void>? _apiAuthReady;

  static const String _browseHomeId = 'car:home';
  static const String _browseTracksId = 'car:home:tracks';
  static const String _browseArtistsId = 'car:home:artists';
  static const String _browseAlbumsId = 'car:home:albums';
  static const String _browseGenresId = 'car:home:genres';
  static const String _browseHistoryId = 'car:history';
  static const String _browseFavoritesId = 'car:favorites';
  static const String _browseRoamId = 'car:roam';
  static const String _browseRoamStartId = 'car:roam:start';
  static const String _browseSearchId = 'car:search';
  static const String _browseArtistPrefix = 'car:artist:';
  static const String _browseAlbumPrefix = 'car:album:';
  static const String _browseGenrePrefix = 'car:genre:';
  static const String _carDrawableUriPrefix =
      'android.resource://com.feiniu.music/drawable/';
  static const String _defaultAlbumArtworkName = 'ic_car_album';

  _FeiNiuAudioHandler(this.player) {
    player.snapshot.addListener(_syncFromPlayer);
    LyricsService.instance.currentLineText.addListener(_onLyricLineChanged);
    MediaNotificationSettings.showLyrics.addListener(
      _onNotificationSettingsChanged,
    );
    MediaNotificationSettings.lyricOnTop.addListener(
      _onNotificationSettingsChanged,
    );
    MediaNotificationSettings.showCloseAction.addListener(
      _onNotificationSettingsChanged,
    );
    MediaNotificationSettings.showFavoriteAction.addListener(
      _onNotificationSettingsChanged,
    );
    MediaNotificationSettings.carBluetoothLyrics.addListener(
      _onNotificationSettingsChanged,
    );
    // 「副屏歌词·跑跑协议」开关同样需要立刻重发一次元数据（带 / 不带歌词两种
    // 形态），并在开启时补一份整首 LRC。
    MediaNotificationSettings.carHomeLyrics.addListener(
      _onCarHomeLyricsChanged,
    );
    // 整首 LRC 每次就绪都要重发一次元数据，让桌面立刻拿到歌词。
    CarHomeLyricsService.instance.lrc.addListener(_onCarHomeLrcChanged);
    _currentLyricLine = LyricsService.instance.currentLineText.value;
    _pendingLyricLine = _currentLyricLine;
    _loadPlatformCapabilities();
    _syncFromPlayer();
  }

  Future<void> _loadPlatformCapabilities() async {
    _supportsCustomActions = await AndroidPlatformService.instance
        .supportsNotificationCustomActions();
    _debugLog('supports custom actions=$_supportsCustomActions');
    _lastPlaybackStateKey = null;
    _syncPlaybackState(player.snapshot.value);
  }

  void _debugLog(String message) {
    // 使用 debugPrint 让日志在 DebugLogService 开启时可见
    debugPrint('[MediaNotification] $message');
  }

  // ---- 封面图本地缓存 ----

  /// flutter_cache_manager（CachedNetworkImage 共用）实例，
  /// 封面图在 App 内已被 CachedNetworkImage 下载过，直接拿本地文件即可。
  static final DefaultCacheManager _coverCache = DefaultCacheManager();

  Future<String> _coverDir() async {
    if (_coverDirPath == null) {
      final dir = await getTemporaryDirectory();
      _coverDirPath = '${dir.path}/notification_covers';
      await io.Directory(_coverDirPath!).create(recursive: true);
    }
    return _coverDirPath!;
  }

  /// 从 flutter_cache_manager 获取本地封面文件。
  /// Android 系统通知栏加载 artUri 时不携带 Cookie 认证头，
  /// 所以必须使用本地文件 URI 而不是远程 API URL。
  Future<Uri?> _getLocalCoverUri(String coverId, {int? updatedAt}) async {
    final url = FeiNiuApiClient.instance.coverUrl(
      coverId,
      size: _systemCoverSize,
      updatedAt: updatedAt,
    );
    _debugLog('getLocalCoverUri coverId=$coverId url=$url');

    // 1. 先查 flutter_cache_manager 已有缓存（CachedNetworkImage 可能已下载过）
    try {
      final cacheObject = await _coverCache.getFileFromCache(url);
      if (cacheObject != null) {
        final cachedPath = cacheObject.file.path;
        _debugLog('cache hit path=$cachedPath');
        final cachedFile = io.File(cachedPath);
        if (await cachedFile.exists()) {
          return Uri.file(cachedPath);
        }
        _debugLog('cache file not found on disk path=$cachedPath');
      } else {
        _debugLog('cache miss');
      }
    } catch (e) {
      _debugLog('get local cover from cache failed: $e');
    }

    // 2. 让 flutter_cache_manager 下载到缓存（带认证头，完成后加入缓存池）
    try {
      // getSingleFile 返回 package:file 的 File 对象，与 dart:io File 不兼容
      final cacheFile = await _coverCache.getSingleFile(
        url,
        headers: FeiNiuApiClient.imageAuthHeaders(),
      );
      final localPath = cacheFile.path;
      _debugLog('getSingleFile ok path=$localPath');
      final localFile = io.File(localPath);
      if (await localFile.exists()) {
        return Uri.file(localPath);
      }
      _debugLog('getSingleFile file not found on disk');
    } catch (e) {
      _debugLog('get local cover via cache manager failed: $e');
    }

    // 3. fallback：下载到 notification_covers 目录（自签名证书兼容）
    try {
      final dir = await _coverDir();
      final suffix = updatedAt != null && updatedAt > 0 ? '_$updatedAt' : '';
      final filePath = '$dir/${coverId}_512$suffix.jpg';
      final file = io.File(filePath);
      if (await file.exists()) {
        _debugLog('fallback file exists path=$filePath');
        return Uri.file(filePath);
      }

      _debugLog('fallback downloading url=$url');
      final httpClient = io.HttpClient()
        ..badCertificateCallback = (_, _, _) => true;
      try {
        final request = await httpClient.getUrl(Uri.parse(url));
        if (FeiNiuApiClient.instance.token.isNotEmpty) {
          final headers = FeiNiuApiClient.instance.authHeaders();
          for (final entry in headers.entries) {
            request.headers.set(entry.key, entry.value);
          }
        }
        final response = await request.close();
        if (response.statusCode == 200) {
          final bytes = await response.fold<List<int>>(
            <int>[],
            (prev, chunk) => prev..addAll(chunk),
          );
          _debugLog('fallback download ok size=${bytes.length}');
          await file.writeAsBytes(bytes);
          return Uri.file(filePath);
        }
        _debugLog('fallback download failed status=${response.statusCode}');
      } finally {
        httpClient.close(force: true);
      }
    } catch (e) {
      _debugLog('cover download fallback failed: $e');
    }
    _debugLog('getLocalCoverUri returning null');
    return null;
  }

  // ---- MediaItem / PlaybackState 构建 ----

  /// [current] 为 true 表示构建「当前播放曲目」的 MediaItem：artUri 用
  /// file:// 本地路径（对齐 NagoMusic 实机验证的方案），audio_service 按
  /// artCacheFile 让原生侧内嵌 ALBUM_ART Bitmap，妙播媒体卡片直接读内嵌
  /// Bitmap。队列/浏览条目（[current] 为 false）仍用 content://，供
  /// Android Auto 等外部进程读取。
  MediaItem _itemFromSong(SongEntity song, {bool current = false}) {
    // artUri: 当前曲目优先 file:// 本地路径；队列条目用「逐曲本地封面缓存」
    // （content:// / file://，外部进程如跑跑桌面 / Android Auto 无需认证头
    // 即可经 ContentResolver 读取）；缓存未就绪时回退带认证头的远程 URL
    // （跑跑桌面读不了远程 URL，由 [_warmQueueCovers] 异步补齐后重新发布）。
    Uri? artUri;
    if (song.coverId != null && song.coverId!.isNotEmpty) {
      if (current && _cachedCoverPath != null && _cachedCoverPath!.isNotEmpty) {
        artUri = Uri.file(_cachedCoverPath!);
      } else if (current && _cachedCoverUri != null) {
        artUri = _cachedCoverUri;
      } else if (_queueCoverArtUris[song.id] != null) {
        artUri = _queueCoverArtUris[song.id];
      } else {
        // 本地封面尚未就绪时发远程 URL，audio_service 会自动下载并缓存
        artUri = Uri.tryParse(
          FeiNiuApiClient.instance.coverUrl(
            song.coverId!,
            size: _systemCoverSize,
            updatedAt: song.updatedAt,
          ),
        );
      }
    }

    return _metadataForSong(song, current: current, artUri: artUri).item;
  }

  ({MediaItem item, bool suppressQueueIndex}) _metadataForSong(
    SongEntity song, {
    bool current = false,
    Uri? artUri,
  }) {
    // 「副屏歌词·跑跑协议」开启时不把歌词写进会话元数据：播放期间 metadata
    // 零变化，车机桌面不会每换一句歌词就重放一次入场动画。整首 LRC 走
    // extras 一次性下发（见 [CarHomeLyricsService]），由桌面自己滚动。
    final muteSessionLyrics = MediaNotificationSettings.carHomeLyrics.value;
    return buildMediaNotificationMetadata(
      song,
      current: current,
      isAndroid: io.Platform.isAndroid,
      isPlaying: player.snapshot.value.isPlaying,
      showLyrics:
          MediaNotificationSettings.showLyrics.value && !muteSessionLyrics,
      lyricOnTop: MediaNotificationSettings.lyricOnTop.value,
      carLyricsEnabled:
          MediaNotificationSettings.carBluetoothLyrics.value &&
          !muteSessionLyrics,
      lyricLine: _currentLyricLine,
      // 用已发布的歌词行（而不是直接读 LyricsService），和标题保持一致：
      // 否则播放进度快照触发的发布会把尚未合并的新歌词提前发出去。
      carLyricLine: _currentLyricLine,
      // 跑跑协议：整首 LRC 一次性放进 extras（只在当前歌曲、开关打开时带）。
      // 内容是常量，播放期间不会变化，因此不会触发任何会话事件。
      carHomeLrc: current && MediaNotificationSettings.carHomeLyrics.value
          ? CarHomeLyricsService.instance.lrc.value
          : null,
      artUri: artUri,
      // 没有 artUri 时不带认证头：否则 audio_service 会按「需要鉴权的封面」
      // 走网络加载分支，多一次无效请求。
      artHeaders: artUri == null ? null : FeiNiuApiClient.imageAuthHeaders(),
    );
  }

  List<MediaItem> _rootBrowseItems() {
    return <MediaItem>[
      _browseCategory(id: _browseHomeId, title: '主页', subtitle: '歌曲、歌手、专辑、风格'),
      _browseCategory(id: _browseHistoryId, title: '最近', subtitle: '最近播放的音乐'),
      _browseCategory(id: _browseFavoritesId, title: '收藏', subtitle: '已收藏的音乐'),
      _browseCategory(id: _browseRoamId, title: '漫游模式', subtitle: '发现下一首喜欢的歌'),
    ];
  }

  List<MediaItem> _homeBrowseItems() {
    return <MediaItem>[
      _browseSection(id: _browseTracksId, title: '歌曲'),
      _browseSection(id: _browseArtistsId, title: '歌手'),
      _browseSection(id: _browseAlbumsId, title: '专辑'),
      _browseSection(id: _browseGenresId, title: '风格'),
    ];
  }

  MediaItem _browseCategory({
    required String id,
    required String title,
    required String subtitle,
  }) {
    return MediaItem(
      id: id,
      title: title,
      playable: false,
      artUri: _browseCategoryArtwork(id),
      displayTitle: title,
      displaySubtitle: subtitle,
      extras: const <String, dynamic>{
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }

  Uri? _browseCategoryArtwork(String id) {
    final drawableName = switch (id) {
      _browseHomeId => 'ic_car_home',
      _browseHistoryId => 'ic_car_history',
      _browseFavoritesId => 'ic_car_favorite',
      _browseRoamId => 'ic_car_roam',
      _ => null,
    };
    if (drawableName == null) return null;
    return Uri.parse('$_carDrawableUriPrefix$drawableName');
  }

  Uri get _defaultAlbumArtwork =>
      Uri.parse('$_carDrawableUriPrefix$_defaultAlbumArtworkName');

  Future<Uri> _browseArtwork(String? coverId) async {
    if (coverId == null || coverId.isEmpty) return _defaultAlbumArtwork;
    try {
      final localPath = await CoverLocalCache.downloadToLocal(coverId);
      return await CoverLocalCache.contentUriForPath(localPath) ??
          _defaultAlbumArtwork;
    } catch (error) {
      _debugLog('load car browse artwork failed: $error');
      return _defaultAlbumArtwork;
    }
  }

  MediaItem _browseSection({required String id, required String title}) {
    return MediaItem(
      id: id,
      title: title,
      playable: false,
      extras: const <String, dynamic>{
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    if (parentMediaId.startsWith(_browseArtistPrefix)) {
      return _loadBrowseSongs(
        parentMediaId: parentMediaId,
        songs: _loadArtistSongs(
          parentMediaId.substring(_browseArtistPrefix.length),
        ),
      );
    }
    if (parentMediaId.startsWith(_browseAlbumPrefix)) {
      return _loadBrowseSongs(
        parentMediaId: parentMediaId,
        songs: _loadAlbumSongs(
          parentMediaId.substring(_browseAlbumPrefix.length),
        ),
      );
    }
    if (parentMediaId.startsWith(_browseGenrePrefix)) {
      return _loadBrowseSongs(
        parentMediaId: parentMediaId,
        songs: _loadGenreSongs(
          parentMediaId.substring(_browseGenrePrefix.length),
        ),
      );
    }
    switch (parentMediaId) {
      case AudioService.browsableRootId:
        return _rootBrowseItems();
      case _browseHomeId:
        return _homeBrowseItems();
      case _browseTracksId:
        return _loadBrowseSongs(
          parentMediaId: _browseTracksId,
          songs: _loadTracks(),
        );
      case _browseArtistsId:
        return _loadArtists();
      case _browseAlbumsId:
        return _loadAlbums();
      case _browseGenresId:
        return _loadGenres();
      case AudioService.recentRootId:
      case _browseHistoryId:
        return _loadBrowseSongs(
          parentMediaId: _browseHistoryId,
          songs: _loadHistorySongs(),
        );
      case _browseFavoritesId:
        return _loadBrowseSongs(
          parentMediaId: _browseFavoritesId,
          songs: _loadFavoriteSongs(),
        );
      case _browseRoamId:
        return <MediaItem>[
          const MediaItem(
            id: _browseRoamStartId,
            title: '开始音乐漫游',
            artist: '根据你的音乐库随机播放',
            playable: true,
            extras: <String, dynamic>{
              AndroidContentStyle.playableHintKey:
                  AndroidContentStyle.listItemHintValue,
            },
          ),
        ];
      default:
        return const <MediaItem>[];
    }
  }

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    final browseSong = _browseSongs[mediaId];
    if (browseSong != null) return browseSong.mediaItem;
    for (final song in player.snapshot.value.queue) {
      if (song.id == mediaId) return _itemFromSong(song);
    }
    return null;
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty) return const <MediaItem>[];
    return _loadBrowseSongs(
      parentMediaId: _browseSearchId,
      songs: _loadSearchSongs(normalizedQuery),
    );
  }

  Future<List<SongEntity>> _loadHistorySongs() async {
    await _ensureApiAuth();
    final pageData = await FeiNiuApiClient.instance.getPlayHistory(
      page: 1,
      size: 40,
    );
    return pageData.list
        .map(FeiNiuTrackService.instance.trackToSongEntity)
        .toList();
  }

  Future<List<SongEntity>> _loadFavoriteSongs() async {
    await _ensureApiAuth();
    final pageData = await FeiNiuApiClient.instance.getFavoriteList(
      page: 1,
      size: 40,
    );
    return pageData.list
        .map(FeiNiuTrackService.instance.trackToSongEntity)
        .toList();
  }

  Future<List<SongEntity>> _loadTracks() async {
    await _ensureApiAuth();
    final pageData = await FeiNiuApiClient.instance.getTrackList(
      page: 1,
      size: 100,
    );
    return pageData.list
        .map(FeiNiuTrackService.instance.trackToSongEntity)
        .toList();
  }

  Future<List<SongEntity>> _loadArtistSongs(String artistId) async {
    await _ensureApiAuth();
    final pageData = await FeiNiuApiClient.instance.getArtistTracks(
      artistGUID: artistId,
      page: 1,
      size: 100,
    );
    return pageData.list
        .map(FeiNiuTrackService.instance.trackToSongEntity)
        .toList();
  }

  Future<List<SongEntity>> _loadAlbumSongs(String albumId) async {
    await _ensureApiAuth();
    final pageData = await FeiNiuApiClient.instance.getAlbumTracks(
      albumGUID: albumId,
      page: 1,
      size: 100,
    );
    return pageData.list
        .map(FeiNiuTrackService.instance.trackToSongEntity)
        .toList();
  }

  Future<List<SongEntity>> _loadGenreSongs(String genreId) async {
    await _ensureApiAuth();
    final pageData = await FeiNiuApiClient.instance.getGenreTracks(
      genreGUID: genreId,
      page: 1,
      size: 100,
    );
    return pageData.list
        .map(FeiNiuTrackService.instance.trackToSongEntity)
        .toList();
  }

  Future<List<MediaItem>> _loadArtists() async {
    try {
      await _ensureApiAuth();
      final pageData = await FeiNiuApiClient.instance.getArtistList(
        page: 1,
        size: 100,
      );
      return await _mapWithConcurrency(pageData.list, _artistItem);
    } catch (error) {
      _debugLog('load car artists failed: $error');
      return const <MediaItem>[];
    }
  }

  Future<List<MediaItem>> _loadAlbums() async {
    try {
      await _ensureApiAuth();
      final pageData = await FeiNiuApiClient.instance.getAlbumList(
        page: 1,
        size: 100,
      );
      return await _mapWithConcurrency(pageData.list, _albumItem);
    } catch (error) {
      _debugLog('load car albums failed: $error');
      return const <MediaItem>[];
    }
  }

  Future<List<MediaItem>> _loadGenres() async {
    try {
      await _ensureApiAuth();
      final pageData = await FeiNiuApiClient.instance.getGenreList(
        page: 1,
        size: 100,
      );
      return pageData.list.map(_genreItem).toList();
    } catch (error) {
      _debugLog('load car genres failed: $error');
      return const <MediaItem>[];
    }
  }

  Future<List<T>> _mapWithConcurrency<S, T>(
    List<S> values,
    Future<T> Function(S value) mapper, {
    int maxConcurrent = 6,
  }) async {
    if (values.isEmpty) return <T>[];
    // 专辑和歌手列表最多各 100 项；限流避免首次进入车机页面时并发下载
    // 过多封面，既拖慢 NAS，也会挤占当前歌曲的封面请求。
    final results = List<T?>.filled(values.length, null);
    var nextIndex = 0;

    Future<void> worker() async {
      while (nextIndex < values.length) {
        final index = nextIndex++;
        results[index] = await mapper(values[index]);
      }
    }

    await Future.wait(
      List<Future<void>>.generate(
        values.length < maxConcurrent ? values.length : maxConcurrent,
        (_) => worker(),
      ),
    );
    return List<T>.generate(values.length, (index) => results[index]!);
  }

  Future<MediaItem> _artistItem(FeiNiuArtist artist) async {
    final hasArtwork = artist.coverId != null && artist.coverId!.isNotEmpty;
    return MediaItem(
      id: '$_browseArtistPrefix${artist.guid}',
      title: artist.name,
      artist: artist.trackCount == null ? null : '${artist.trackCount} 首歌曲',
      playable: false,
      artUri: hasArtwork ? await _browseArtwork(artist.coverId) : null,
      extras: <String, dynamic>{
        AndroidContentStyle.browsableHintKey: hasArtwork
            ? AndroidContentStyle.categoryGridItemHintValue
            : AndroidContentStyle.listItemHintValue,
      },
    );
  }

  Future<MediaItem> _albumItem(FeiNiuAlbum album) async {
    return MediaItem(
      id: '$_browseAlbumPrefix${album.guid}',
      title: album.name,
      artist: album.trackCount == null ? null : '${album.trackCount} 首歌曲',
      playable: false,
      artUri: await _browseArtwork(album.coverId),
      extras: const <String, dynamic>{
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.categoryGridItemHintValue,
      },
    );
  }

  MediaItem _genreItem(FeiNiuGenre genre) {
    return MediaItem(
      id: '$_browseGenrePrefix${genre.guid}',
      title: genre.name,
      artist: '${genre.trackCount} 首歌曲',
      playable: false,
      extras: const <String, dynamic>{
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }

  Future<List<SongEntity>> _loadSearchSongs(String query) async {
    await _ensureApiAuth();
    return FeiNiuTrackService.instance.searchTracks(query);
  }

  Future<void> _ensureApiAuth() {
    return _apiAuthReady ??= FeiNiuApiClient.instance.tryLoadAuth().then(
      (_) {},
    );
  }

  Future<List<MediaItem>> _loadBrowseSongs({
    required String parentMediaId,
    required Future<List<SongEntity>> songs,
  }) async {
    try {
      return _cacheBrowseSongs(
        parentMediaId: parentMediaId,
        songs: await songs,
      );
    } catch (error) {
      _debugLog('load car browse data failed for $parentMediaId: $error');
      return const <MediaItem>[];
    }
  }

  List<MediaItem> _cacheBrowseSongs({
    required String parentMediaId,
    required List<SongEntity> songs,
  }) {
    _browseSongs.removeWhere(
      (_, entry) => entry.parentMediaId == parentMediaId,
    );
    final queue = List<SongEntity>.unmodifiable(
      songs.where((song) => (song.uri ?? '').trim().isNotEmpty),
    );
    return List<MediaItem>.generate(queue.length, (index) {
      final song = queue[index];
      final mediaId = '$parentMediaId:track:$index:${song.id}';
      final item = _browseSongItem(song, mediaId);
      _browseSongs[mediaId] = _CarBrowseSong(
        parentMediaId: parentMediaId,
        mediaItem: item,
        queue: queue,
        index: index,
      );
      return item;
    });
  }

  MediaItem _browseSongItem(SongEntity song, String mediaId) {
    final artist = song.artistDisplayName.trim();
    return MediaItem(
      id: mediaId,
      title: song.title,
      artist: artist.isEmpty ? null : artist,
      album: song.albumDisplayName,
      artUri: song.coverId == _lastCoverId ? _cachedCoverUri : null,
      duration: song.durationMs == null
          ? null
          : Duration(milliseconds: song.durationMs!),
      playable: true,
      displayTitle: song.title,
      displaySubtitle: artist.isEmpty ? song.albumDisplayName : artist,
      extras: const <String, dynamic>{
        AndroidContentStyle.playableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }

  Future<void> _playBrowseMediaId(String mediaId) async {
    if (mediaId == _browseRoamStartId) {
      await player.startRoamPlayback();
      return;
    }
    final browseSong = _browseSongs[mediaId];
    if (browseSong != null) {
      await player.playQueue(browseSong.queue, browseSong.index);
      return;
    }
    final queue = player.snapshot.value.queue;
    final index = queue.indexWhere((song) => song.id == mediaId);
    if (index >= 0) await player.playQueue(queue, index);
  }

  @override
  Future<void> playFromMediaId(String mediaId, [Map<String, dynamic>? extras]) {
    return _playBrowseMediaId(mediaId);
  }

  @override
  Future<void> playMediaItem(MediaItem mediaItem) {
    return _playBrowseMediaId(mediaItem.id);
  }

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final results = await search(query, extras);
    if (results.isNotEmpty) await _playBrowseMediaId(results.first.id);
  }

  /// 会话进度锚点：播放中用引擎实时进度（见 [PlayerService.livePosition]），
  /// 其余情况回退快照。
  Duration _anchoredPosition(PlaybackSnapshot snap) {
    if (!snap.isPlaying) return snap.position;
    final live = player.livePosition;
    if (live <= Duration.zero && snap.position > Duration.zero) {
      // 引擎未就绪（返回 0）时不回退进度，避免副屏歌词被拉回开头。
      return snap.position;
    }
    return live;
  }

  PlaybackState _stateFromSnap(PlaybackSnapshot snap) {
    final playing = snap.isPlaying;
    final queueIndex = _publishedQueueIds.indexOf(snap.song?.id ?? '');
    final song = snap.song;
    final suppressQueueIndex =
        song != null &&
        _metadataForSong(song, current: true).suppressQueueIndex;
    // 自定义按键（关闭/收藏）只有 Android 通知栏有实现。iOS/macOS 的
    // MPRemoteCommandCenter 没有 custom action：若把 MediaControl.custom
    // 放进 controls，其 action 枚举恰好落到 changeRepeatMode 命令位，
    // 锁屏/控制中心会出现一个点按无响应的「单曲循环」按钮。故仅 Android 下发。
    final isAndroid = io.Platform.isAndroid;
    final showClose =
        isAndroid &&
        _supportsCustomActions &&
        MediaNotificationSettings.showCloseAction.value;
    final showFavorite =
        isAndroid &&
        _supportsCustomActions &&
        MediaNotificationSettings.showFavoriteAction.value;
    final favoriteIcon = _isFavorite
        ? 'drawable/audio_service_favorite_on'
        : 'drawable/audio_service_favorite';
    final controls = <MediaControl>[
      MediaControl.skipToPrevious,
      playing ? MediaControl.pause : MediaControl.play,
      MediaControl.skipToNext,
    ];
    if (showClose) {
      controls.add(
        MediaControl.custom(
          name: _actionCloseApp,
          androidIcon: 'drawable/audio_service_close',
          label: '关闭',
        ),
      );
    }
    if (showFavorite) {
      controls.add(
        MediaControl.custom(
          name: _actionFavorite,
          androidIcon: favoriteIcon,
          label: _isFavorite ? '已收藏' : '收藏',
        ),
      );
    }
    final processing = snap.queue.isEmpty
        ? AudioProcessingState.idle
        : AudioProcessingState.ready;
    return PlaybackState(
      controls: controls,
      systemActions: const {
        MediaAction.seek,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: processing,
      playing: playing,
      // 锚点精度修复：updateTime 在 PlaybackState 构造时取 now，而
      // snap.position 来自 250ms 节流快照，两者错位会让系统媒体会话的
      // (position, lastPositionUpdateTime) 锚点天然滞后 250~400ms。跑跑桌面
      // 按锚点外推副屏歌词 → 整体慢一拍；滞后越过桌面 300ms 推送死区时，
      // 每次状态发布都把副屏歌词拉回去重推 → 反复进退。播放中直查引擎取
      // 实时 position 与 updateTime 对齐；直查失败（引擎未就绪返回 0）或
      // 暂停时回退快照值，避免把副屏拉回开头。
      updatePosition: _anchoredPosition(snap),
      bufferedPosition: snap.bufferedPosition,
      // 系统媒体进度按 speed 外推剩余播放时间：倍速播放时必须同步真实倍率，
      // 否则通知栏/Android Auto 的进度条以 1× 估算、随倍速漂移。
      speed: player.speed.value,
      queueIndex: !suppressQueueIndex && queueIndex >= 0 ? queueIndex : null,
    );
  }

  // ---- 同步方法 ----

  // 通知权限在首次真正开始播放时才请求（保持原有交互），
  // 避免应用启动时（仅注册 MediaSession 用于 Android Auto 发现）
  // 就弹出系统权限对话框。
  void _requestNotificationPermissionIfNeeded(PlaybackSnapshot snap) {
    if (_notificationPermissionRequested || !snap.isPlaying) return;
    _notificationPermissionRequested = true;
    if (!io.Platform.isAndroid) return;
    Permission.notification.status.then((status) {
      if (!status.isGranted) {
        _debugLog('requesting Android notification permission');
        Permission.notification.request();
      }
    });
  }

  void _syncFromPlayer() {
    final snap = player.snapshot.value;
    _requestNotificationPermissionIfNeeded(snap);
    final songId = snap.song?.id;
    final songChanged = songId != _lastSongId;
    if (songId != _lastSongId) {
      _lastSongId = songId;
      _currentLyricLine = null;
      _pendingLyricLine = null;
      _lyricPublishTimer?.cancel();
      _lyricPublishTimer = null;
      _debugLog('song changed to ${snap.song?.title ?? 'none'}');
    }

    if (songChanged) {
      final song = snap.song;
      _cachedCoverUri = null;
      if (song != null && song.coverId != null && song.coverId!.isNotEmpty) {
        _lastCoverId = song.coverId;
        if (io.Platform.isAndroid) {
          // HyperOS 媒体卡片只在首次渲染 Metadata 时读取 ALBUM_ART（Bitmap），
          // 之后仅更新 artUri（哪怕换成 content://）也不会刷新封面图。
          // 因此这里等本地封面解析完成（content:// / file://，audio_service
          // 原生侧会把它转成 Bitmap 嵌入 Metadata）再发布队列 + 当前曲目，
          // 避免任何「无 Bitmap」的 Metadata 先进入系统被妙播固定成无封面。
          // 解析期间 _syncMediaItem 由 _coverResolving 抑制。
          _publishWithLocalArt(song);
        } else {
          _syncQueue(snap);
          _syncMediaItem();
        }
      } else {
        _syncQueue(snap);
        _syncMediaItem();
      }
    } else {
      _syncQueue(snap);
      _syncMediaItem();
    }
    _syncPlaybackState(snap);
    if (songChanged) {
      _refreshFavoriteState();
      _prewarmQueueCovers(snap);
    }
  }

  /// 后台预下载队列接下来几首歌的封面（按 [_systemCoverSize]）。封面首请求
  /// 会触发服务端生成、可能 >2s；切歌时 `_resolveLocalArtUri` 只有 2s 超时。
  /// 预下载后切到这些歌时封面已在本地缓存，解析瞬时完成，妙播/通知拿到内嵌
  /// Bitmap 的 Metadata，而不是回退远程 URL。
  void _prewarmQueueCovers(PlaybackSnapshot snap) {
    final queue = snap.queue;
    if (queue.length < 2) return;
    final next = queue.skip(1).take(3);
    for (final song in next) {
      final coverId = song.coverId;
      if (coverId == null || coverId.isEmpty) continue;
      unawaited(
        CoverLocalCache.downloadToLocal(
          coverId,
          updatedAt: song.updatedAt,
          size: _systemCoverSize,
        ),
      );
    }
  }

  /// 封面就绪后再发布队列 + MediaItem，保证首次进入系统的 Metadata 内含
  /// ALBUM_ART Bitmap（HyperOS 需要）。最多等 [_coverResolveTimeout]，
  /// 超时/失败回退远程 URL（Android Auto 仍有 audio_service 自带下载兜底），
  /// 并后台继续解析、完成后重发本地封面。
  Future<void> _publishWithLocalArt(SongEntity song) async {
    _coverResolving = true;
    ({String? path, Uri? contentUri})? resolved;
    try {
      resolved = await _resolveLocalCover(song).timeout(_coverResolveTimeout);
    } catch (_) {
      _debugLog('resolve cover timeout, fallback to remote artUri');
    } finally {
      _coverResolving = false;
    }
    if (song.id != _lastSongId) return; // 已切歌，丢弃过期结果
    final localPath = resolved?.path;
    final hasLocal = localPath != null && localPath.isNotEmpty;
    if (hasLocal) {
      _cachedCoverPath = localPath;
      _cachedCoverUri = resolved?.contentUri;
    }
    // 队列与当前曲目都改用本地封面（_syncQueue 的 artUri 去重键保证这次会
    // 重新发布）：当前曲目 Metadata 用 file://（内嵌 Bitmap 供妙播），队列
    // 条目用 content://（供 Android Auto 跨进程读取）。
    _syncQueue(player.snapshot.value);
    _syncMediaItem();
    if (!hasLocal) {
      // 本地封面未就绪：已按远程 URL 发布兜底，后台完成后重发本地封面。
      unawaited(_syncAndUpdateCover(song));
    }
  }

  /// 解析封面到本地：返回本地文件路径 + 给外部进程（Android Auto）的
  /// content:// URI。路径用于当前曲目 Metadata 的 file:// artUri
  /// （audio_service 按 artCacheFile 让原生侧内嵌 ALBUM_ART Bitmap，
  /// 妙播媒体卡片读内嵌 Bitmap）。失败返回 (path: null, contentUri: null)。
  Future<({String? path, Uri? contentUri})> _resolveLocalCover(
    SongEntity song,
  ) async {
    final localPath = await CoverLocalCache.downloadToLocal(
      song.coverId!,
      updatedAt: song.updatedAt,
      size: _systemCoverSize,
    );
    if (localPath != null && localPath.isNotEmpty) {
      final contentUri = await CoverLocalCache.contentUriForPath(localPath);
      return (path: localPath, contentUri: contentUri);
    }
    // 回退：老路径下载（file:// 或 null）。
    final fallbackUri = await _getLocalCoverUri(
      song.coverId!,
      updatedAt: song.updatedAt,
    );
    if (fallbackUri != null && fallbackUri.scheme == 'file') {
      return (path: fallbackUri.toFilePath(), contentUri: null);
    }
    return (path: null, contentUri: fallbackUri);
  }

  /// 封面缓存完成后刷新媒体项，使车机和系统媒体客户端读取本地封面。
  Future<void> _syncAndUpdateCover(SongEntity song) async {
    if (song.coverId == null || song.coverId!.isEmpty) return;
    try {
      _debugLog(
        'syncAndUpdateCover song=${song.title} coverId=${song.coverId}',
      );
      final resolved = await _resolveLocalCover(song);
      _debugLog(
        'syncAndUpdateCover path=${resolved.path} contentUri=${resolved.contentUri}',
      );
      if (resolved.path != null && song.id == _lastSongId) {
        _cachedCoverPath = resolved.path;
        _cachedCoverUri = resolved.contentUri;
      }
      // 拿到本地封面（或返回 null）后再同步队列和当前曲目
      _syncQueue(player.snapshot.value);
      _syncMediaItem();
    } catch (error) {
      _debugLog('sync car cover failed: $error');
    }
  }

  /// 将应用内播放队列发布给系统媒体会话。
  void _syncQueue(PlaybackSnapshot snap) {
    final sessionQueue = _queueForMediaSession(snap);
    // 快照每 250ms 一次；队列和封面都没变时不再逐首构建 MediaItem，
    // 长队列（全部歌曲随机播放）下这是后台播放的持续 CPU 开销。
    if (identical(sessionQueue, _lastQueueSource) &&
        _cachedCoverUri == _lastQueueCoverUri) {
      return;
    }
    _lastQueueSource = sessionQueue;
    _lastQueueCoverUri = _cachedCoverUri;
    final items = sessionQueue.map(_itemFromSong).toList();
    // 去重键包含 artUri：封面解析完成后（远程 URL → content://）必须重新
    // 发布队列，否则外部客户端（Android Auto / 妙播）读到的队列条目仍是
    // 无法加载的远程 URL，卡片不显示封面。
    final queueKey = items
        .map((i) => '${i.id}|${i.artUri?.toString() ?? ''}')
        .join('|');
    if (queueKey == _lastQueueKey) return;
    _lastQueueKey = queueKey;
    _publishedQueueIds = sessionQueue.map((song) => song.id).toList();
    queue.add(items);
    // 跑跑桌面协议：异步补齐队列封面的本地缓存，逐首就绪后重发队列
    // （queueKey 含 artUri，无变化时下面的去重会拦住重复发布）。
    _warmQueueCovers(sessionQueue);
  }

  /// 为队列歌曲逐首下载封面到本地缓存并登记 [_queueCoverArtUris]。
  ///
  /// 桌面端只读队列前 30 项的封面（com.carhome.media.x.e: take(list, 30)），
  /// 因此配合开窗（[_windowQueueForPaopao]）只需要暖前 30 首。串行下载避免
  /// 一次性压垮 NAS；解析完成后每首重发一次队列（无变化时被 queueKey 去重）。
  void _warmQueueCovers(List<SongEntity> songs) {
    if (!MediaNotificationSettings.carHomeLyrics.value) return;
    if (_queueCoverWarmFuture != null) return;
    final pending = songs
        .take(_paopaoQueueWindow)
        .where((song) => !_queueCoverArtUris.containsKey(song.id))
        .where((song) => !_queueCoverFailedIds.contains(song.id))
        .where((song) => song.coverId != null && song.coverId!.isNotEmpty)
        .toList();
    if (pending.isEmpty) return;
    _queueCoverWarmFuture = _resolveQueueCovers(pending);
  }

  Future<void> _resolveQueueCovers(List<SongEntity> pending) async {
    try {
      for (final song in pending) {
        try {
          final localPath = await CoverLocalCache.downloadToLocal(
            song.coverId!,
            updatedAt: song.updatedAt,
            size: _systemCoverSize,
          );
          if (localPath != null && localPath.isNotEmpty) {
            final uri = await CoverLocalCache.contentUriForPath(localPath);
            _queueCoverArtUris[song.id] = uri ?? Uri.file(localPath);
            // 清掉 identical() 快路径缓存，强制 _syncQueue 重建 MediaItem：
            // artUri 变化会让 queueKey 去重放行，重新发布队列。
            _lastQueueSource = null;
            _syncQueue(player.snapshot.value);
          } else {
            _queueCoverFailedIds.add(song.id);
          }
        } catch (_) {
          _queueCoverFailedIds.add(song.id);
        }
        // 播放中快照仍在持续触发 _syncQueue；warm 完成前不再排队新任务，
        // 一轮结束后下次快照自然续跑剩余部分。
        if (_queueCoverWarmFuture == null) return;
      }
    } finally {
      _queueCoverWarmFuture = null;
    }
  }

  List<SongEntity> _queueForMediaSession(PlaybackSnapshot snap) {
    if (!player.roamActive || snap.queue.isEmpty) {
      _roamQueueAnchorId = null;
      _stableRoamQueue = null;
      return _windowQueueForPaopao(snap.queue);
    }
    final anchorId = snap.queue.first.id;
    if (_roamQueueAnchorId != anchorId || _stableRoamQueue == null) {
      _roamQueueAnchorId = anchorId;
      _stableRoamQueue = List<SongEntity>.unmodifiable(snap.queue.take(2));
    }
    return _windowQueueForPaopao(_stableRoamQueue!);
  }

  /// 跑跑桌面（carhome）只为队列**前 30 项**加载封面
  /// （com.carhome.media.x.e → take(list, 30)），且其副屏「多专辑翻页」的
  /// 页面 = 当前曲目前后各取若干队列项。长队列（全部歌曲随机播放）下，
  /// 深处曲目的翻页会落在 30 项封面预算之外 → 全是空白页。
  ///
  /// 因此「副屏歌词·跑跑协议」开启且队列超过 30 首时，把发布给系统媒体
  /// 会话的队列**开窗**到当前曲目 ±15 首（共 30 首）：所有翻页都落在封面
  /// 预算内，切歌时窗口随 currentIndex 滑动。PlaybackState 的 queueIndex
  /// 本就按已发布队列（_publishedQueueIds）计算，桌面据此定位当前页，无需
  /// 额外处理；skipToQueueItem 同样按已发布队列映射回真实索引。
  static const int _paopaoQueueWindow = 30;

  List<SongEntity>? _paopaoWindowCache;
  String? _paopaoWindowSig;

  List<SongEntity> _windowQueueForPaopao(List<SongEntity> queue) {
    if (!MediaNotificationSettings.carHomeLyrics.value) return queue;
    if (queue.length <= _paopaoQueueWindow) return queue;
    final rawIndex = player.currentIndex.value;
    final index = rawIndex < 0
        ? 0
        : (rawIndex >= queue.length ? queue.length - 1 : rawIndex);
    var start = index - _paopaoQueueWindow ~/ 2;
    if (start < 0) start = 0;
    if (start + _paopaoQueueWindow > queue.length) {
      start = queue.length - _paopaoQueueWindow;
    }
    final sig =
        '${queue.length}|$start|${queue[index].id}|${queue.first.id}|'
        '${queue.last.id}';
    if (_paopaoWindowCache != null && _paopaoWindowSig == sig) {
      return _paopaoWindowCache!;
    }
    _paopaoWindowSig = sig;
    _paopaoWindowCache = List<SongEntity>.unmodifiable(
      queue.sublist(start, start + _paopaoQueueWindow),
    );
    return _paopaoWindowCache!;
  }

  void _syncMediaItem() {
    final current = player.snapshot.value.song;
    // 封面解析中：等 _publishWithLocalArt 拿到本地封面（content://，原生侧
    // 会内嵌 ALBUM_ART Bitmap）再发布。此刻若发布，artUri 是远程 URL、
    // Metadata 无 Bitmap，HyperOS 妙播卡片一旦以无封面渲染就不再刷新。
    if (current != null &&
        current.coverId != null &&
        current.coverId!.isNotEmpty &&
        io.Platform.isAndroid &&
        _coverResolving) {
      return;
    }
    // 注意：歌词行更新时封面必须照常带上。实测某些车机拿到「无封面」的
    // Metadata 会切到自己的缺省封面版式，反而制造出「每行歌词换一次版式」
    // 的闪烁，因此这里不做任何封面裁剪。
    final item = current != null
        ? _itemFromSong(current, current: true)
        : null;
    // itemKey 必须包含车载歌词行：当「通知显示歌词」关闭时，title/artist/
    // displaySubtitle 不含歌词，连续歌词行会产生相同 itemKey 被去重吞掉，
    // 导致车机收不到歌词更新。
    // 同时必须包含跑跑协议的整首 LRC：歌词是异步加载的，元数据先发布、歌词后
    // 到达，只带 hashCode 就能在不拼大字符串的前提下感知「歌词到了」。
    final itemKey = item == null
        ? 'none'
        : [
            item.id,
            item.title,
            item.artist ?? '',
            item.displayTitle ?? '',
            item.displaySubtitle ?? '',
            item.artUri?.toString() ?? '',
            item.extras?['android.media.metadata.LYRICS'] ?? '',
            item.extras?['android.media.metadata.LYRIC']?.hashCode ?? 0,
          ].join('|');
    if (itemKey == _lastMediaItemKey) return;
    _lastMediaItemKey = itemKey;
    mediaItem.add(item);
  }

  void _syncPlaybackState(PlaybackSnapshot snap) {
    final next = _stateFromSnap(snap);
    // 发布键刻意不含 position / bufferedPosition：播放进度每 250ms 都在变，
    // 把它们算进去等于「每秒给车机发 4 次会话事件」。车机会把每一次会话事件
    // 当成一次刷新，重新走一遍入库动画（封面墙收拢、卡片重绘），表现就是
    // 封面跟着不停闪；SystemUI、HyperOS 媒体卡片、蓝牙、息屏显示同样被高频
    // 唤醒，熄屏后台播放耗电明显。进度由 updatePosition + speed 外推，
    // 只在偏离外推值（拖动、卡顿）时补发。
    final stateKey = [
      snap.song?.id ?? '',
      snap.index,
      snap.isPlaying,
      next.processingState.name,
      next.queueIndex,
      snap.duration?.inMilliseconds ?? -1,
      player.speed.value,
      _isFavorite,
      MediaNotificationSettings.showLyrics.value,
      MediaNotificationSettings.lyricOnTop.value,
      MediaNotificationSettings.showCloseAction.value,
      MediaNotificationSettings.showFavoriteAction.value,
      MediaNotificationSettings.carBluetoothLyrics.value,
      _supportsCustomActions,
    ].join('|');
    // 拖动进度条 / 切歌跳转这类跳变外推不出来，必须真发一次状态。
    final now = DateTime.now();
    final seeked = mediaSessionPositionDrifted(
      sentPosition: _lastSentPosition,
      sentAt: _lastSentAt,
      playing: snap.isPlaying,
      speed: player.speed.value,
      position: snap.position,
      now: now,
    );
    if (stateKey == _lastPlaybackStateKey && !seeked) {
      _refreshPlaybackHeartbeat(snap.isPlaying);
      return;
    }
    _lastPlaybackStateKey = stateKey;
    _markStatePublished(snap);
    playbackState.add(next);
    _refreshPlaybackHeartbeat(snap.isPlaying);
  }

  void _markStatePublished(PlaybackSnapshot snap) {
    _lastSentPosition = snap.position;
    _lastSentAt = DateTime.now();
  }

  /// 播放中每 [_playbackHeartbeatInterval] 兜底校正一次进度；暂停/停止时
  /// 直接停掉，避免待机状态下还往车机发事件。
  void _refreshPlaybackHeartbeat(bool playing) {
    if (!playing) {
      _playbackHeartbeatTimer?.cancel();
      _playbackHeartbeatTimer = null;
      return;
    }
    if (_playbackHeartbeatTimer != null) return;
    _playbackHeartbeatTimer = Timer.periodic(
      _playbackHeartbeatInterval,
      (timer) {
        final snap = player.snapshot.value;
        if (!snap.isPlaying) {
          timer.cancel();
          _playbackHeartbeatTimer = null;
          return;
        }
        _markStatePublished(snap);
        playbackState.add(_stateFromSnap(snap));
      },
    );
  }

  void _onLyricLineChanged() {
    final next = LyricsService.instance.currentLineText.value;
    // 同一行歌词重复通知（逐字歌词、翻译行回退）直接丢弃，否则会白白
    // 触发一次 MediaItem 发布。
    if (next == _pendingLyricLine) return;
    _pendingLyricLine = next;
    // 合并连续歌词行：短时间内的多次切行压成一次发布，避免车机连帧刷新。
    // 播放进度快照触发的 _syncMediaItem 用的是已发布的 _currentLyricLine，
    // 不会抢先把新歌词发出去，因此这里的合并是有效的。
    _lyricPublishTimer?.cancel();
    _lyricPublishTimer = Timer(_lyricPublishDebounce, _flushLyricLine);
    // 注意：这里不再同步 PlaybackState。播放状态本来就随播放进度快照
    // 周期性发布，歌词行再补发一次会让同一次歌词切换产生两个会话事件，
    // 车机侧表现为卡片被刷新两次。
  }

  /// 把待发布歌词行落实并发布一次 MediaItem。
  void _flushLyricLine() {
    _lyricPublishTimer?.cancel();
    _lyricPublishTimer = null;
    if (_pendingLyricLine == _currentLyricLine) return;
    _currentLyricLine = _pendingLyricLine;
    _syncMediaItem();
  }

  /// 「副屏歌词·跑跑协议」开关变化：重发一次元数据（让 artist / subtitle 立刻
  /// 收起或恢复歌词）。整首 LRC 由 [CarHomeLyricsService] 重新计算后通知本服务
  /// 发布，因此这里只需要让缓存失效。
  void _onCarHomeLyricsChanged() {
    _lastMediaItemKey = null;
    CarHomeLyricsService.instance.invalidate();
    _syncMediaItem();
  }

  /// 整首 LRC 就绪 / 切歌清空时重新发布一次元数据。一条歌只发生一两次，
  /// 播放期间不会重复触发。
  void _onCarHomeLrcChanged() {
    _lastMediaItemKey = null;
    _syncMediaItem();
  }

  void _onNotificationSettingsChanged() {
    if (!MediaNotificationSettings.showLyrics.value) {
      _currentLyricLine = null;
    } else {
      _currentLyricLine = LyricsService.instance.currentLineText.value;
    }
    _pendingLyricLine = _currentLyricLine;
    _lyricPublishTimer?.cancel();
    _lyricPublishTimer = null;
    // 设置变了要重发完整元数据（含封面），同时立刻重发一次播放状态，
    // 让车机/通知栏上的按钮与文案同步（这是用户操作，允许发事件）。
    _syncMediaItem();
    _lastPlaybackStateKey = null;
    _markStatePublished(player.snapshot.value);
    playbackState.add(_stateFromSnap(player.snapshot.value));
  }

  void _refreshFavoriteState() {
    final song = player.snapshot.value.song;
    if (song == null) return;
    // 从服务器查询收藏状态
    FeiNiuFavoriteService.instance.isFavorite(song.id).then((fav) {
      _updateFavorite(fav);
    });
  }

  void _updateFavorite(bool value) {
    if (_isFavorite == value) return;
    _isFavorite = value;
    _debugLog('favorite state changed: $_isFavorite');
    playbackState.add(_stateFromSnap(player.snapshot.value));
  }

  // ---- 通知按钮回调 ----

  @override
  Future<void> skipToNext() async {
    // 零跑 2024+ 会把同一次方控按键再发一条普通媒体键；车机广播已经执行过时
    // 这里必须丢弃，否则一次按键切两首。开关关闭时该方法恒为 true。
    if (!await LeapmotorWheelKeys.instance.claimNext()) return;
    _debugLog('skipToNext action');
    await player.next();
  }

  @override
  Future<void> skipToPrevious() async {
    if (!await LeapmotorWheelKeys.instance.claimPrevious()) return;
    _debugLog('skipToPrevious action');
    await player.previous();
  }

  @override
  Future<void> seek(Duration position) {
    _debugLog('seek action ${position.inMilliseconds}ms');
    return player.seek(position);
  }

  @override
  Future<void> skipToQueueItem(int index) {
    _debugLog('skipToQueueItem action index=$index');
    // Android Auto / 系统媒体中心的队列列表点选曲目时调用，
    // 必须真正跳到对应索引（原实现恒为 next()，点队列无效）。
    // 跑跑协议开启且长队列时，发布给会话的队列是当前曲目 ±15 的开窗视图
    // （[_windowQueueForPaopao]）：外部传入的 index 是「已发布队列」的相对
    // 索引，需按 _publishedQueueIds 映射回真实队列索引，不能直接透传。
    final ids = _publishedQueueIds;
    if (MediaNotificationSettings.carHomeLyrics.value &&
        ids.isNotEmpty &&
        index >= 0 &&
        index < ids.length) {
      final songId = ids[index];
      final queue = player.snapshot.value.queue;
      final realIndex = queue.indexWhere((song) => song.id == songId);
      if (realIndex >= 0) return player.skipToIndex(realIndex);
    }
    return player.skipToIndex(index);
  }

  @override
  Future<void> customAction(String name, [Map<String, dynamic>? extras]) async {
    _debugLog('customAction name=$name');
    if (name == _actionCloseApp) {
      _debugLog('close action');
      await stop();
      return;
    }
    if (name == _actionFavorite) {
      final song = player.snapshot.value.song;
      if (song == null) return;
      if (_isFavorite) {
        _debugLog('favorite remove action song=${song.title}');
        try {
          await FeiNiuFavoriteService.instance.unfavorite(song.id);
          _updateFavorite(false);
        } catch (e) {
          _debugLog('unfavorite failed: $e');
        }
      } else {
        _debugLog('favorite add action song=${song.title}');
        try {
          await FeiNiuFavoriteService.instance.favorite(song.id);
          _updateFavorite(true);
        } catch (e) {
          _debugLog('favorite failed: $e');
        }
      }
      return;
    }
    return super.customAction(name, extras);
  }

  @override
  Future<void> play() async {
    if (!await LeapmotorWheelKeys.instance.claimPlayPause()) return;
    _debugLog('play action');
    await player.play();
  }

  @override
  Future<void> pause() async {
    if (!await LeapmotorWheelKeys.instance.claimPlayPause()) return;
    _debugLog('pause action');
    await player.pause();
  }

  @override
  Future<void> stop() {
    _debugLog('stop action');
    return player.stopAndClear();
  }
}

class _CarBrowseSong {
  const _CarBrowseSong({
    required this.parentMediaId,
    required this.mediaItem,
    required this.queue,
    required this.index,
  });

  final String parentMediaId;
  final MediaItem mediaItem;
  final List<SongEntity> queue;
  final int index;
}
