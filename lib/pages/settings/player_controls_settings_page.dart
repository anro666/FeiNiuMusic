import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/state/settings_notification_state.dart';
import '../../app/state/settings_state.dart';
import '../../components/index.dart';

class PlayerControlsSettingsPage extends StatefulWidget {
  const PlayerControlsSettingsPage({super.key});

  @override
  State<PlayerControlsSettingsPage> createState() =>
      _PlayerControlsSettingsPageState();
}

class _PlayerControlsSettingsPageState
    extends State<PlayerControlsSettingsPage> {
  @override
  void initState() {
    super.initState();
    PlayerBottomActionSettings.ensureLoaded();
    MiniPlayerInfoSettings.ensureLoaded();
    AppPlaybackQueueSettings.ensureLoaded();
    AppPlaybackAudioFocusSettings.ensureLoaded();
    // 方向盘开关的状态要读出来，否则冷启动直接进本页会显示成关闭。
    MediaNotificationSettings.ensureLoaded();
  }

  _BottomActionConfig _actionConfigByKey(String key) {
    switch (key) {
      case 'playback_mode':
        return _BottomActionConfig(
          key: key,
          title: '随机/顺序按钮',
          subtitle: '控制播放模式切换',
          notifier: PlayerBottomActionSettings.showPlaybackMode,
          onChanged: PlayerBottomActionSettings.setShowPlaybackMode,
        );
      case 'sleep_timer':
        return _BottomActionConfig(
          key: key,
          title: '定时按钮',
          subtitle: '显示睡眠定时入口',
          notifier: PlayerBottomActionSettings.showSleepTimer,
          onChanged: PlayerBottomActionSettings.setShowSleepTimer,
        );
      case 'equalizer':
        return _BottomActionConfig(
          key: key,
          title: '均衡器按钮',
          subtitle: '在播放页底栏打开均衡器',
          notifier: PlayerBottomActionSettings.showEqualizer,
          onChanged: PlayerBottomActionSettings.setShowEqualizer,
        );
      case 'playlist':
        return _BottomActionConfig(
          key: key,
          title: '播放队列按钮',
          subtitle: '查看与调整播放队列',
          notifier: PlayerBottomActionSettings.showPlaylist,
          onChanged: PlayerBottomActionSettings.setShowPlaylist,
        );
      default:
        return _BottomActionConfig(
          key: 'more',
          title: '更多按钮',
          subtitle: '显示歌曲详情入口',
          notifier: PlayerBottomActionSettings.showMore,
          onChanged: PlayerBottomActionSettings.setShowMore,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = AppPageScaffold.scrollableBottomPadding(
      context,
      showMiniPlayer: false,
    );
    return AppPageScaffold(
      extendBodyBehindAppBar: true,
      appBar: const AppTopBar(
        title: '播放器控制',
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      showMiniPlayer: false,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPadding),
        children: [
          AppSettingSection(
            title: '播放行为',
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: MiniPlayerInfoSettings.showLyricsInSubtitle,
                builder: (context, enabled, _) {
                  return AppSettingTile(
                    title: '播放器控件显示歌词',
                    subtitle: '开启后用当前歌词替代歌手名，长歌词会随播放自动滚动',
                    trailing: Switch.adaptive(
                      value: enabled,
                      onChanged: (value) {
                        MiniPlayerInfoSettings.setShowLyricsInSubtitle(value);
                      },
                    ),
                  );
                },
              ),
              ValueListenableBuilder<int>(
                valueListenable: AppPlaybackQueueSettings.maxQueueLength,
                builder: (context, limit, _) {
                  // 低队列数量时提供更细的调节粒度，数量越大步进越大：
                  // 10–100 每次 10 首，100–500 每次 25 首，500–1000 每次 50 首。
                  final queueLimits = <int>[
                    ...List<int>.generate(10, (index) => (index + 1) * 10),
                    ...List<int>.generate(16, (index) => 125 + index * 25),
                    ...List<int>.generate(10, (index) => 550 + index * 50),
                  ];
                  final sliderIndex = queueLimits.indexOf(limit);
                  final currentIndex = sliderIndex >= 0
                      ? sliderIndex
                      : queueLimits.indexOf(
                          queueLimits.reduce(
                            (a, b) =>
                                (a - limit).abs() <= (b - limit).abs() ? a : b,
                          ),
                        );
                  return AppSettingSlider(
                    title: '播放队列上限',
                    description: '播放队列最多保留的歌曲数，超出后自动裁剪（10–1000）',
                    value: currentIndex.toDouble(),
                    min: 0,
                    max: (queueLimits.length - 1).toDouble(),
                    divisions: queueLimits.length - 1,
                    valueText: '$limit 首',
                    onChanged: (value) {
                      final index = value.round().clamp(
                        0,
                        queueLimits.length - 1,
                      );
                      AppPlaybackQueueSettings.setMaxQueueLength(
                        queueLimits[index],
                      );
                    },
                  );
                },
              ),
              ValueListenableBuilder<bool>(
                valueListenable: AppPlaybackAudioFocusSettings.exclusiveFocus,
                builder: (context, enabled, _) {
                  return AppSettingTile(
                    title: '不与其他应用一起播放',
                    subtitle:
                        '开启后将不会与其他应用一起播放，此功能可能受系统影响不起作用，'
                        'iOS关闭后锁屏/控制中心/AirPods 的播放控制可能失效',
                    trailing: Switch.adaptive(
                      value: enabled,
                      onChanged: (value) {
                        AppPlaybackAudioFocusSettings.setExclusiveFocus(value);
                      },
                    ),
                  );
                },
              ),
            ],
          ),
          if (Platform.isAndroid)
            AppSettingSection(
              title: '车机方向盘',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    '零跑 2024 款起（C10/C11 等）的车机不把方向盘按键转成系统'
                    '媒体键，只发一条自家广播，所以不开这项方向盘完全没反应。'
                    '同一次按键车机还会再发一条系统媒体键，两条通道共用 350 毫秒'
                    '判重，不会切两首。\n'
                    '仅限把飞牛直接装在车机系统里时使用：装在跑跑桌面容器里的，'
                    '方控由桌面接管，开这项只会和桌面抢同一条广播。'
                    '2021–2023 款是另一套协议，本项无效。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: MediaNotificationSettings.leapmotorWheel,
                  builder: (context, enabled, _) {
                    return AppSettingTile(
                      title: '零跑方向盘控制（2024 款起）',
                      subtitle: '方向盘上一首 / 下一首 / 播放暂停',
                      trailing: Switch.adaptive(
                        value: enabled,
                        onChanged: (value) {
                          MediaNotificationSettings.setLeapmotorWheel(value);
                        },
                      ),
                    );
                  },
                ),
              ],
            ),
          AppSettingSection(
            title: '底部操作栏',
            children: [
              ValueListenableBuilder<List<String>>(
                valueListenable: PlayerBottomActionSettings.actionOrder,
                builder: (context, order, _) {
                  return ReorderableListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    onReorderItem: (oldIndex, newIndex) {
                      final next = List<String>.from(order);
                      final item = next.removeAt(oldIndex);
                      next.insert(newIndex, item);
                      PlayerBottomActionSettings.setActionOrder(next);
                    },
                    itemCount: order.length,
                    itemBuilder: (context, index) {
                      final key = order[index];
                      final config = _actionConfigByKey(key);
                      return AppSettingTile(
                        key: ValueKey(key),
                        title: config.title,
                        subtitle: config.subtitle,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ValueListenableBuilder<bool>(
                              valueListenable: config.notifier,
                              builder: (context, enabled, _) {
                                return Switch.adaptive(
                                  value: enabled,
                                  onChanged: (value) {
                                    config.onChanged(value);
                                  },
                                );
                              },
                            ),
                            ReorderableDragStartListener(
                              index: index,
                              child: const Padding(
                                padding: EdgeInsets.only(left: 8),
                                child: Icon(Icons.drag_handle_rounded),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BottomActionConfig {
  final String key;
  final String title;
  final String subtitle;
  final ValueNotifier<bool> notifier;
  final Future<void> Function(bool) onChanged;

  const _BottomActionConfig({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.notifier,
    required this.onChanged,
  });
}
