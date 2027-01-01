import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/providers/app_providers.dart';
import '../../app/theme/app_tokens.dart';
import '../../core/constants/app_info.dart';
import '../../core/network/api_client.dart';
import '../../core/utils/dev_env.dart';
import '../../core/logging/app_logger.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
import '../danmaku/danmaku_providers.dart';
import '../danmaku/danmaku_settings.dart';
import '../danmaku/widgets/danmaku_overlay.dart';
import '../danmaku/widgets/danmaku_panel.dart';
import 'arrow_key_gesture.dart';
import 'data/line_session.dart';
import 'data/public_short.dart';
import 'data/play_models.dart';
import 'play_providers.dart';
import '../catalog/data/guest_catalog.dart';
import '../catalog/widgets/guest_results.dart';
import 'widgets/cycani_login_dialog.dart';

/// 网络代理由系统环境提供。缺少 httpproxy 时，FFmpeg 无法按整集
/// 打开 HLS，播放器可能退回到逐条播放几秒钟的分片。
PlayerConfiguration playbackConfiguration(String? internalId) {
  final source = internalId?.split(':').first;
  if (source != CatalogSource.acfun.key && source != CatalogSource.xdm.key) {
    return const PlayerConfiguration();
  }
  return const PlayerConfiguration(
    protocolWhitelist: ['tcp', 'tls', 'http', 'https', 'httpproxy', 'crypto'],
  );
}

/// 播放页。
///
/// 三种模式：
/// - 公共短片：按固定片单 ID 打开，复用首帧检测和线路切换；
/// - 在线：`/watch/{source}:{id}/{episode}`，由对应的播放源取得线路；
/// - 本地：`/watch/local?path=...`，直接播本地文件（不依赖任何账号）。
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    super.key,
    this.internalId,
    this.episode = 1,
    this.localPath,
    this.short,
  });

  final String? internalId;
  final int episode;
  final String? localPath;
  final PublicShort? short;

  bool get isLocal => localPath != null && localPath!.isNotEmpty;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> with WindowListener {
  late Player _player;
  late VideoController _controller;
  late final void Function({
    required AnimeSummary? summary,
    required int episode,
    required int positionSeconds,
    required int durationSeconds,
    required String episodeTitle,
  }) _saveProgress;
  late final AppLogger _log;
  late Widget _video;

  final List<StreamSubscription<dynamic>> _subs = [];

  bool _playing = false;
  bool _buffering = true;
  bool _controlsVisible = true;
  bool _fullscreen = false;
  bool _muted = false;
  bool _ready = false;
  bool _connecting = false;
  bool _usedPlayer = false;
  int _retryPosition = 0;
  FrameProbe? _probe;
  LineSession? _session;
  String get _lineKey => 'play.lastLine.v1:${widget.internalId}';

  String? _error;
  String _errorTitle = '播放失败';

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 100;
  double _speed = 1.0;
  double _speedBeforeHold = 1.0;
  bool _holdingFastForward = false;
  late final ArrowKeyHoldGesture _arrowKeyGesture;

  Timer? _hideTimer;
  Timer? _saveTimer;

  AnimeDetail? _detail;
  AnimeEpisode? _episode;
  List<PlayLine> _lines = const [];
  String _sectionId = '';
  int _lineIndex = 0;
  AnimeSummary? _guestSummary;
  bool _needsLogin = false;
  bool _showDanmakuPanel = false;
  bool _completed = false;

  int get _episodeIndex => widget.episode;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    // 提前拿好保存函数：dispose 阶段再用 ref 会抛异常（导致进度没写进去）
    _saveProgress = ref.read(saveProgressProvider);
    _log = ref.read(appLoggerProvider);
    _createPlayer();
    _load();
    if (DevEnv.shotFullscreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _toggleFullscreen();
      });
    }
    // 截图/调试用：直接展开弹幕面板
    if (Platform.environment['DSH_SHOT_PANEL'] == '1') {
      _showDanmakuPanel = true;
    }
    _arrowKeyGesture = ArrowKeyHoldGesture(
      onShortPress: () => _seekRelative(5),
      onLongPressStart: _holdFastForward,
      onLongPressEnd: _releaseFastForward,
    );
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  void _createPlayer() {
    _player = Player(configuration: playbackConfiguration(widget.internalId));
    _controller = VideoController(_player);
    // 限制 mpv 的前向/回退缓存：长播时默认缓存能涨到几百 MB
    final platform = _player.platform;
    if (platform is NativePlayer) {
      platform.setProperty('demuxer-max-bytes', '64MiB');
      platform.setProperty('demuxer-max-back-bytes', '24MiB');
      platform.getProperty('demuxer-max-bytes').then((value) {
        _log.debug('play', 'mpv demuxer-max-bytes=$value');
      });
    }
    // 每条线路只创建一次：控件层频繁 setState 时不要重建 Video（重建纹理容易卡死）
    _video = Video(
      key: ObjectKey(_player),
      controller: _controller,
      controls: NoVideoControls,
      fit: BoxFit.contain,
    );
    _bindPlayer();
  }

  void _releasePlayer() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    final old = _player;
    unawaited(() async {
      try {
        await old.stop().timeout(const Duration(seconds: 2));
      } catch (_) {
        // 即使连接超时也要尝试释放底层资源。
      }
      await old.dispose().catchError((_) {});
    }());
  }

  void _bindPlayer() {
    _subs.add(_player.stream.playing.listen((v) => setState(() => _playing = v)));
    _subs.add(_player.stream.buffering
        .listen((v) => setState(() => _buffering = v)));
    _subs.add(_player.stream.position
        .listen((v) => setState(() => _position = v)));
    _subs.add(_player.stream.duration
        .listen((v) => setState(() => _duration = v)));
    _subs.add(_player.stream.volume
        .listen((v) => setState(() => _volume = v)));
    _subs.add(_player.stream.rate.listen((v) => setState(() => _speed = v)));
    _subs.add(_player.stream.completed.listen((value) {
      if (!mounted) return;
      if (!_ready) return;
      if (!value) {
        setState(() => _completed = false);
        return;
      }
      // 自动连播：设置里开着、且有下一集，就直接切过去
      final autoNext = ref.read(autoPlayNextProvider);
      if (autoNext && _hasNext) {
        _completed = false;
        _gotoEpisode(_episodeIndex + 1);
        return;
      }
      setState(() => _completed = true);
    }));
    _subs.add(_player.stream.error.listen((e) {
      if (!mounted || e.trim().isEmpty) return;
      if (_connecting) {
        _probe?.fail(e);
      } else if ((_ready || widget.isLocal) && !_completed) {
        if (widget.isLocal) {
          setState(() {
            _ready = false;
            _error = lineError(e);
          });
        } else {
          _session!.fail(_lineIndex, lineError(e));
          unawaited(_tryLines(_position.inSeconds));
        }
      }
    }));
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _ready = false;
      _guestSummary = null;
      _needsLogin = false;
      _lines = const [];
      _session = null;
    });

    try {
      final film = widget.short;
      if (film != null) {
        _lines = film.lines;
        _session = LineSession(_lines);
        await _tryLines(_retryPosition);
        return;
      }
      if (widget.isLocal) {
        _errorTitle = '本地文件播放失败';
        await _player.open(Media(widget.localPath!));
        if (!mounted || _error != null) return;
        _scheduleHide();
        setState(() {
          _ready = true;
          _errorTitle = '本地文件播放失败';
        });
        return;
      }

      final internalId = widget.internalId ?? '';
      final raw = await ref.read(animeDetailProvider(internalId).future);
      if (!mounted) return;
      _guestSummary = raw.summary;
      final plan = await ref.read(mediaPlanProvider(internalId).future);
      if (!mounted) return;
      final detail = plan.numbers.isEmpty && plan.builtinEnabled ? raw : AnimeDetail(
        summary: raw.summary,
        episodes: plan.merge(raw.episodes),
      );
      final target = episodeByIndex(detail.episodes, _episodeIndex);
      if (target == null) {
        setState(() {
          _errorTitle = plan.builtinEnabled ? '没有可播放的分集' : '未匹配到已启用的片源';
          _error = '当前源没有第 $_episodeIndex 集，请返回选择其他集数或稍后再试';
        });
        return;
      }

      final sectionId = target.sectionId;
      final source = detail.summary.source;
      final adapter = ref.read(playbackSourcesProvider).forSource(source);
      final lines = await plan.lines(
        target.index,
        adapter != null && adapter.canPlay(target)
            ? () => ref.refresh(playLinesProvider((source: source, episode: target)).future)
            : null,
      );
      if (!mounted) return;

      final resume = await readResumePosition(
        ref.read(historyDaoProvider), internalId, target.index,
      );
      if (!mounted) return;

      String? preferred;
      try {
        preferred = await ref.read(settingsDaoProvider).get(_lineKey);
      } catch (_) {
        _log.debug('play', '无法读取线路偏好，按默认顺序播放');
      }
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _episode = target;
        _lines = lines;
        _lineIndex = 0;
        _sectionId = sectionId;
      });

      _session = LineSession(lines, preferred: plan.numbers.contains(target.index) ? null : preferred);
      await _tryLines(_retryPosition > 0 ? _retryPosition : resume);
    } catch (e) {
      if (!mounted) return;
      final message = widget.isLocal ? lineError(e) : e is ApiException ? e.userMessage : '$e';
      setState(() {
        if (widget.isLocal) {
          _errorTitle = '本地文件播放失败';
          _error = message;
        } else if (message.contains('登录')) {
          _needsLogin = true;
          _errorTitle = '需要登录次元城';
          _error = message;
        } else {
          _errorTitle = '加载失败';
          _error = message;
        }
      });
    }
  }

  Future<void> _rememberLine(String name) async {
    try {
      await ref.read(settingsDaoProvider).set(_lineKey, name);
    } catch (_) {
      _log.debug('play', '本次线路偏好未保存');
    }
  }

  Future<void> _tryLines(int resume) async {
    if (_connecting || !mounted) return;
    final session = _session!;
    _retryPosition = resume;
    _saveTimer?.cancel();
    _save();
    _hideTimer?.cancel();
    final rate = _holdingFastForward ? _speedBeforeHold : _speed;
    final volume = _volume;
    _holdingFastForward = false;
    _connecting = true;
    _ready = false;
    _completed = false;
    _error = null;
    _controlsVisible = true;
    while (mounted) {
      final index = session.next();
      if (index == null) {
        _player.stop().catchError((_) {});
        setState(() {
          _connecting = false;
          _errorTitle = '所有线路均播放失败';
          _error = session.report;
        });
        return;
      }
      // 首帧通知仅触发一次。换线时隔离旧控制器的所有事件，防止迟到的画面或错误串线。
      if (_usedPlayer) {
        _releasePlayer();
        _createPlayer();
      }
      _usedPlayer = true;
      setState(() {
        _lineIndex = index;
        _position = _duration = Duration.zero;
        _playing = false;
        _buffering = true;
      });
      final player = _player;
      final controller = _controller;
      final probe = _probe = FrameProbe();
      final line = _lines[index];
      final failure = await probe.run(() async {
        final platform = player.platform;
        final timeout = line.networkTimeout;
        if (platform is NativePlayer && timeout != null) {
          await platform.setProperty('network-timeout', timeout.inSeconds.toString());
          if (!mounted || _probe != probe) return;
        }
        await player.setVolume(volume);
        if (!mounted || _probe != probe) return;
        await player.setRate(rate);
        if (!mounted || _probe != probe) return;
        await player.open(Media(
          line.url,
          httpHeaders: widget.short == null
              ? (line.referer == null ? null : {'Referer': line.referer!})
              : const {
                  'User-Agent': 'AnimeClient/${AppInfo.version} (${AppInfo.repository})',
                },
        ));
        await controller.waitUntilFirstFrameRendered;
        if (resume > 0 && mounted && _probe == probe) {
          await player.seek(Duration(seconds: resume));
        }
      }, timeout: line.firstFrameTimeout);
      if (!mounted || _probe != probe) return;
      _probe = null;
      if (failure != null) {
        _log.debug('play', '线路 ${index+1} 失败：$failure');
        session.fail(index, failure);
        continue;
      }
      setState(() {
        _ready = true;
        _connecting = false;
        if (resume > 0) _position = Duration(seconds: resume);
      });
      _log.debug('play', '线路 ${index+1} 已出画面，续播 $resume 秒');
      final name = session.safeName(_lines[index]);
      if (name != null && widget.internalId != null) unawaited(_rememberLine(name));
      _scheduleHide();
      _startSaveTimer();
      return;
    }
  }

  void _startSaveTimer() {
    _saveTimer?.cancel();
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _save());
  }

  void _save() {
    final detail = _detail;
    final ep = _episode;
    if (!_ready || detail == null || ep == null) return;
    if (_position.inSeconds <= 0) return;
    _saveProgress(
      summary: detail.summary,
      episode: ep.index,
      positionSeconds: _position.inSeconds,
      durationSeconds: _duration.inSeconds,
      episodeTitle: ep.title,
    );
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _arrowKeyGesture.dispose();
    _hideTimer?.cancel();
    _saveTimer?.cancel();
    _save();
    if (_fullscreen) {
      windowManager.setFullScreen(false).catchError((_) {});
    }
    windowManager.removeListener(this);
    _probe?.cancel();
    _probe = null;
    _releasePlayer();
    super.dispose();
  }

  // ---------------------------------------------------------------- 交互

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_playing || !_ready) return;
    _hideTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  DateTime _lastShow = DateTime.fromMillisecondsSinceEpoch(0);

  void _showControls() {
    final now = DateTime.now();
    if (_controlsVisible &&
        now.difference(_lastShow) < const Duration(milliseconds: 500)) {
      _scheduleHide();
      return;
    }
    _lastShow = now;
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  /// 按住右键 → 2 倍速；松开还原（常见的"按住快进"手势）。
  Future<void> _holdFastForward() async {
    if (!_ready || _holdingFastForward) return;
    _holdingFastForward = true;
    _speedBeforeHold = _speed;
    _log.debug('play', 'hold-right: 2.0x（原 $_speed）');
    await _player.setRate(2.0);
    if (mounted) setState(() {});
  }

  Future<void> _releaseFastForward() async {
    if (!_holdingFastForward) return;
    _holdingFastForward = false;
    final restored = _speedBeforeHold == 2.0 ? 1.0 : _speedBeforeHold;
    _log.debug('play', 'hold-right: 恢复 $restored x');
    await _player.setRate(restored);
    if (mounted) setState(() {});
  }

  void _togglePlay() {
    if (!_ready) return;
    _player.playOrPause();
    _showControls();
  }

  Future<void> _toggleFullscreen() async {
    _fullscreen = !_fullscreen;
    await windowManager.setFullScreen(_fullscreen);
    if (mounted) setState(() {});
  }

  Future<void> _seek(Duration position) async {
    if (!_ready) return;
    final max = _duration;
    var target = position;
    if (target < Duration.zero) target = Duration.zero;
    if (max > Duration.zero && target > max) target = max;
    await _player.seek(target);
    _showControls();
  }

  Future<void> _setSpeed(double speed) async {
    await _player.setRate(speed);
    if (mounted) setState(() => _speed = speed);
  }

  /// 键盘 → ：短按跳 5 秒；按住超过 350ms 进入 2 倍速，松开还原。
  bool _onHardwareKey(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.arrowRight) return false;
    _arrowKeyGesture.handle(event);
    return true;
  }

  void _seekRelative(int seconds) {
    _seek(_position + Duration(seconds: seconds));
  }

  Future<void> _playLine(int index) async {
    if (_connecting || index < 0 || index >= _lines.length) return;
    final resume = _ready ? _position.inSeconds : _retryPosition;
    _session = LineSession(_lines, selected: index);
    await _tryLines(resume);
  }

  bool get _hasPrev {
    final eps = _detail?.episodes ?? const <AnimeEpisode>[];
    return eps.isNotEmpty && episodeByIndex(eps, _episodeIndex - 1) != null;
  }

  bool get _hasNext {
    final eps = _detail?.episodes ?? const <AnimeEpisode>[];
    return eps.isNotEmpty && episodeByIndex(eps, _episodeIndex + 1) != null;
  }

  void _gotoEpisode(int index) {
    final id = widget.internalId;
    if (id == null) return;
    context.pushReplacement(
      '/watch/${Uri.encodeComponent(id)}/$index',
    );
  }

  // ---------------------------------------------------------------- 构建

  @override
  Widget build(BuildContext context) {
    final title = widget.short?.title ?? (widget.isLocal
        ? (widget.localPath ?? '').split(RegExp(r'[\\/]')).last
        : '${_detail?.summary.title ?? '加载中'}${_episode == null ? '' : ' · ${_episode!.title}'}');

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): _togglePlay,
        const SingleActivator(LogicalKeyboardKey.keyK): _togglePlay,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _seekRelative(-5),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _player.setVolume((_volume + 5).clamp(0, 100)),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _player.setVolume((_volume - 5).clamp(0, 100)),
        const SingleActivator(LogicalKeyboardKey.keyM): () {
          _muted = !_muted;
          _player.setVolume(_muted ? 0 : 100);
        },
        const SingleActivator(LogicalKeyboardKey.keyD): () =>
            ref.read(danmakuSettingsProvider.notifier).toggleEnabled(),
        const SingleActivator(LogicalKeyboardKey.keyF): _toggleFullscreen,
        const SingleActivator(LogicalKeyboardKey.keyJ): () => _seekRelative(-10),
        const SingleActivator(LogicalKeyboardKey.keyL): () => _seekRelative(10),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_fullscreen) {
            _toggleFullscreen();
          } else {
            _back();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: MouseRegion(
            onHover: (_) => _showControls(),
            child: GestureDetector(
              // 单击画面 = 暂停/继续；双击 = 全屏
              onTap: _togglePlay,
              onDoubleTap: _toggleFullscreen,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_ready || _connecting)
                    _video
                  else
                    const ColoredBox(color: Colors.black),
                  if (_ready && _episode != null)
                    _buildDanmakuLayer(),
                  if (!_connecting && !_ready && _error == null && !widget.isLocal && widget.short == null)
                    const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      CircularProgressIndicator(strokeWidth: 3),
                      SizedBox(height: 16),
                      Text('正在获取分集与线路', style: TextStyle(color: Colors.white)),
                    ])),
                  if (_connecting)
                    Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const CircularProgressIndicator(strokeWidth: 3),
                      const SizedBox(height: 16),
                      Text('正在连接 ${_session!.label(_lineIndex)}',
                          style: const TextStyle(color: Colors.white)),
                    ])),
                  if (_buffering && _ready)
                    const Center(
                      child: SizedBox(
                        width: 42,
                        height: 42,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      ),
                    ),
                  if (_holdingFastForward)
                    Positioned(
                      top: 56,
                      right: 16,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: AppRadius.pillAll,
                        ),
                        child: const Text(
                          '2x 快进中',
                          style: TextStyle(color: Colors.white, fontSize: 12),
                        ),
                      ),
                    ),
                  if (_completed && _error == null && _needsLogin == false)
                    _CompletedPanel(
                      hasNext: _hasNext,
                      onReplay: () {
                        setState(() => _completed = false);
                        _player.seek(Duration.zero);
                        _player.play();
                      },
                      onNext: () {
                        setState(() => _completed = false);
                        if (_hasNext) _gotoEpisode(_episodeIndex + 1);
                      },
                      onBack: _back,
                    ),
                  if (_error != null) _ErrorPanel(
                    title: _errorTitle,
                    message: _error!,
                    guest: _guestSummary == null ? null : guestMatch(ref, _guestSummary!),
                    needsLogin: _needsLogin,
                    onRetry: _load,
                    onLogin: _openLogin,
                    onBack: _back,
                  ),
                  if (_showDanmakuPanel)
                    Positioned(
                      top: 0,
                      right: 0,
                      bottom: 0,
                      child: DanmakuPanel(
                        internalId: widget.internalId,
                        onClose: () => setState(() => _showDanmakuPanel = false),
                      ),
                    ),
                  AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: AppDurations.normal,
                    child: IgnorePointer(
                      ignoring: !_controlsVisible,
                      child: _buildChrome(title),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _back() async {
    // 全屏下直接返回会让主界面也停在全屏，先还原窗口
    if (_fullscreen) {
      _fullscreen = false;
      await windowManager.setFullScreen(false);
    }
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  /// 最小化到任务栏（全屏时没有系统标题栏，需要播放器自己提供）
  Future<void> _minimize() async {
    await windowManager.minimize();
  }

  Future<void> _openLogin() async {
    final ok = await CycaniLoginDialog.show(context);
    if (!mounted) return;
    if (ok || ref.read(cycaniSessionProvider) != null) _load();
  }

  Widget _buildDanmakuLayer() {
    final settings = ref.watch(danmakuSettingsProvider);
    final request = (
      internalId: widget.internalId ?? '',
      sectionId: _sectionId,
      episode: _episode?.index ?? 1,
      summary: _detail!.summary,
      line: _lines[_lineIndex],
    );
    final bundle = ref.watch(danmakuBundleProvider(request));
    final items = bundle.asData?.value.items ?? const [];
    final offset = ref.watch(danmakuOffsetProvider(request.internalId)).valueOrNull ?? 0;
    return DanmakuOverlay(
      key: ValueKey((request,offset)),
      items: items,
      position: _position - Duration(milliseconds: offset),
      playing: _playing,
      playbackRate: settings.followSpeed ? _speed : 1.0,
      opacity: settings.opacity,
      fontSize: settings.fontSize,
      speedFactor: settings.speedFactor,
      maxOnScreen: settings.maxOnScreen,
      blockedPattern: settings.blockedPattern,
      enabled: settings.enabled && items.isNotEmpty,
      showScroll: settings.showScroll,
      showTop: settings.showTop,
      showBottom: settings.showBottom,
      areaRatio: settings.areaRatio,
      density: settings.density,
      topMargin: settings.topMargin,
      bottomMargin: settings.bottomMargin,
      outlineWidth: settings.outlineWidth,
    );
  }

  Widget _buildChrome(String title) {
    return Column(
      children: [
        _TopBar(
          title: title,
          onBack: _back,
          onFullscreen: _toggleFullscreen,
          fullscreen: _fullscreen,
          onMinimize: _minimize,
        ),
        const Spacer(),
        _BottomBar(
          playing: _playing,
          position: _position,
          duration: _duration,
          volume: _volume,
          speed: _speed,
          hasPrev: _hasPrev,
          hasNext: _hasNext,
          lines: _lines,
          lineIndex: _lineIndex,
          hasEpisodes: (_detail?.episodes.isNotEmpty ?? false),
          onPlayPause: _togglePlay,
          onSeek: _seek,
          onPrev: () {
            if (_episode != null) _gotoEpisode(_episodeIndex - 1);
          },
          onNext: () {
            if (_episode != null) _gotoEpisode(_episodeIndex + 1);
          },
          onVolume: (v) => _player.setVolume(v),
          onSpeed: _setSpeed,
          onFullscreen: _toggleFullscreen,
          onPickLine: _playLine,
          onShowEpisodes: _showEpisodes,
          onOpenDanmakuPanel: () =>
              setState(() => _showDanmakuPanel = !_showDanmakuPanel),
        ),
      ],
    );
  }

  Future<void> _showEpisodes() async {
    final detail = _detail;
    if (detail == null || detail.episodes.isEmpty) return;
    setState(() => _controlsVisible = true);
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: const Color(0xFF141418),
      builder: (context) => _EpisodeSheet(
        episodes: detail.episodes,
        current: _episodeIndex,
      ),
    );
    if (picked != null) _gotoEpisode(picked);
  }

  @override
  void onWindowBlur() {
    // 失焦时松开快进，避免"按住右键切走窗口"后一直 2 倍速
    _releaseFastForward();
  }

  @override
  void onWindowLeaveFullScreen() {
    if (_fullscreen) setState(() => _fullscreen = false);
  }
}

// ---------------------------------------------------------------- 顶部栏

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.onBack,
    required this.onFullscreen,
    required this.fullscreen,
    required this.onMinimize,
  });

  final String title;
  final VoidCallback onBack;
  final VoidCallback onFullscreen;
  final bool fullscreen;
  final VoidCallback onMinimize;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC000000), Colors.transparent],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            tooltip: '返回（Esc）',
          ),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: Colors.white),
            ),
          ),
          // 全屏时系统标题栏被隐藏，这里补上最小化 / 还原 / 关闭
          if (fullscreen)
            IconButton(
              onPressed: onMinimize,
              icon: const Icon(Icons.remove_rounded, color: Colors.white),
              tooltip: '最小化',
            ),
          IconButton(
            onPressed: onFullscreen,
            icon: Icon(
              fullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              color: Colors.white,
            ),
            tooltip: fullscreen ? '退出全屏（Esc）' : '全屏（F）',
          ),
          if (fullscreen)
            IconButton(
              onPressed: onBack,
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              tooltip: '关闭播放（Esc）',
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 底部控制

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.playing,
    required this.position,
    required this.duration,
    required this.volume,
    required this.speed,
    required this.hasPrev,
    required this.hasNext,
    required this.lines,
    required this.lineIndex,
    required this.hasEpisodes,
    required this.onPlayPause,
    required this.onSeek,
    required this.onPrev,
    required this.onNext,
    required this.onVolume,
    required this.onSpeed,
    required this.onFullscreen,
    required this.onPickLine,
    required this.onShowEpisodes,
    required this.onOpenDanmakuPanel,
  });

  final bool playing;
  final Duration position;
  final Duration duration;
  final double volume;
  final double speed;
  final bool hasPrev;
  final bool hasNext;
  final List<PlayLine> lines;
  final int lineIndex;
  final bool hasEpisodes;
  final VoidCallback onPlayPause;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final ValueChanged<double> onVolume;
  final ValueChanged<double> onSpeed;
  final VoidCallback onFullscreen;
  final ValueChanged<int> onPickLine;
  final VoidCallback onShowEpisodes;
  final VoidCallback onOpenDanmakuPanel;

  @override
  Widget build(BuildContext context) {
    final total = duration.inMilliseconds.toDouble();
    final current = position.inMilliseconds.toDouble().clamp(0.0, total);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 32, 16, 12),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xDD000000), Colors.transparent],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(_fmt(position),
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
              Expanded(
                child: Slider(
                  value: total <= 0 ? 0 : current,
                  max: total <= 0 ? 1 : total,
                  onChanged: total <= 0
                      ? null
                      : (v) => onSeek(Duration(milliseconds: v.round())),
                ),
              ),
              Text(_fmt(duration),
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ],
          ),
          Row(
            children: [
              IconButton(
                onPressed: hasPrev ? onPrev : null,
                icon: const Icon(Icons.skip_previous_rounded,
                    color: Colors.white),
                tooltip: '上一集',
              ),
              IconButton(
                onPressed: onPlayPause,
                iconSize: 34,
                icon: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: Colors.white,
                ),
                tooltip: '播放/暂停（空格）',
              ),
              IconButton(
                onPressed: hasNext ? onNext : null,
                icon:
                    const Icon(Icons.skip_next_rounded, color: Colors.white),
                tooltip: '下一集',
              ),
              const SizedBox(width: 8),
              PopupMenuButton<double>(
                tooltip: '倍速',
                initialValue: speed,
                onSelected: onSpeed,
                itemBuilder: (context) => [
                  for (final s in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                    PopupMenuItem(value: s, child: Text('${s}x')),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 8),
                  child: Text('${speed}x',
                      style: const TextStyle(color: Colors.white)),
                ),
              ),
              if (lines.length > 1)
                PopupMenuButton<int>(
                  tooltip: '线路',
                  initialValue: lineIndex,
                  onSelected: onPickLine,
                  itemBuilder: (context) => [
                    for (var i = 0; i < lines.length; i++)
                      PopupMenuItem(value: i, child: Text(lines[i].name)),
                  ],
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    child: Text('线路 ${lineIndex + 1}/${lines.length}',
                        style: const TextStyle(color: Colors.white)),
                  ),
                ),
              const Spacer(),
              const Icon(Icons.volume_up_rounded,
                  color: Colors.white70, size: 18),
              SizedBox(
                width: 90,
                child: Slider(
                  value: volume.clamp(0, 100),
                  max: 100,
                  onChanged: onVolume,
                ),
              ),
              IconButton(
                onPressed: onOpenDanmakuPanel,
                icon: const Icon(Icons.subtitles_rounded, color: Colors.white),
                tooltip: '弹幕设置',
              ),
              IconButton(
                onPressed: hasEpisodes ? onShowEpisodes : null,
                icon: const Icon(Icons.list_rounded, color: Colors.white),
                tooltip: '选集',
              ),
              IconButton(
                onPressed: onFullscreen,
                icon: const Icon(Icons.fullscreen_rounded, color: Colors.white),
                tooltip: '全屏（F）',
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}

// ---------------------------------------------------------------- 选集

class _EpisodeSheet extends StatelessWidget {
  const _EpisodeSheet({required this.episodes, required this.current});

  final List<AnimeEpisode> episodes;
  final int current;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('选集（共 ${episodes.length} 集）',
                style: const TextStyle(color: Colors.white, fontSize: 16)),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final ep in episodes)
                      ChoiceChip(
                        label: Text('${ep.index}'),
                        selected: ep.index == current,
                        onSelected: (_) => Navigator.of(context).pop(ep.index),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 错误面板

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({
    required this.title,
    required this.message,
    required this.guest,
    required this.needsLogin,
    required this.onRetry,
    required this.onLogin,
    required this.onBack,
  });

  final String title;
  final String message;
  final GuestShow? guest;
  final bool needsLogin;
  final VoidCallback onRetry;
  final VoidCallback onLogin;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xF2000000),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  needsLogin ? Icons.lock_outline_rounded : Icons.error_outline,
                  color: Colors.white70,
                  size: 40,
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  style: const TextStyle(color: Colors.white, fontSize: 18),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white60, fontSize: 13),
                ),
                const SizedBox(height: 20),
                if (guest != null) ...[
                  const Text(
                    '试试游客片单 · 平台选集',
                    style: TextStyle(color: Colors.white),
                  ),
                  const SizedBox(height: 8),
                  GuestButtons(show: guest!),
                  const SizedBox(height: 12),
                ],
                Wrap(
                  spacing: 12,
                  children: [
                    if (needsLogin)
                      FilledButton(
                        onPressed: onLogin,
                        child: const Text('登录次元城'),
                      ),
                    FilledButton.tonal(
                      onPressed: onRetry,
                      child: const Text('重试'),
                    ),
                    TextButton(onPressed: onBack, child: const Text('返回')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 播放结束面板：重播 / 下一集。
class _CompletedPanel extends StatelessWidget {
  const _CompletedPanel({
    required this.hasNext,
    required this.onReplay,
    required this.onNext,
    required this.onBack,
  });

  final bool hasNext;
  final VoidCallback onReplay;
  final VoidCallback onNext;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xE6000000),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check_circle_outline_rounded,
                color: Colors.white70, size: 44),
            const SizedBox(height: 12),
            const Text('本集播放结束',
                style: TextStyle(color: Colors.white, fontSize: 18)),
            const SizedBox(height: 20),
            Wrap(
              spacing: 12,
              children: [
                FilledButton.tonal(
                  onPressed: onReplay,
                  child: const Text('重播'),
                ),
                if (hasNext)
                  FilledButton(
                    onPressed: onNext,
                    child: const Text('下一集'),
                  ),
                TextButton(onPressed: onBack, child: const Text('返回')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
