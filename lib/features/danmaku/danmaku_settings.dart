import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers/app_providers.dart';
import '../play/play_providers.dart' show tokenVaultProvider;
import 'data/danmaku_models.dart';

/// 弹幕设置（持久化在 settings 表）。
class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = true,
    this.followSpeed = true,
    this.sources = const {
      DanmakuSource.server,
      DanmakuSource.bilibili,
    },
    this.opacity = 0.85,
    this.fontSize = 22,
    this.speedFactor = 1.0,
    this.maxOnScreen = 80,
    this.showScroll = true,
    this.showTop = true,
    this.showBottom = true,
    this.areaRatio = 1.0,
    this.density = 1.0,
    this.topMargin = 0.0,
    this.bottomMargin = 0.0,
    this.outlineWidth = 1.2,
    this.blockedWords = const [],
    this.dandanplayAppId = '',
    this.dandanplayAppSecret = '',
  });

  final bool enabled;

  /// 弹幕滚动速度跟随播放倍速。
  final bool followSpeed;
  final Set<DanmakuSource> sources;
  final double opacity;
  final double fontSize;
  final double speedFactor;
  final int maxOnScreen;

  /// 分模式开关。
  final bool showScroll;
  final bool showTop;
  final bool showBottom;

  /// 弹幕占屏幕高度的比例（0.2~1.0）。
  final double areaRatio;

  /// 密度（0.2~1.0）：实际同屏上限 = maxOnScreen * density。
  final double density;

  /// 顶部 / 底部边距（逻辑像素）。
  final double topMargin;
  final double bottomMargin;

  /// 描边宽度（0 = 无描边）。
  final double outlineWidth;
  final List<String> blockedWords;
  final String dandanplayAppId;
  final String dandanplayAppSecret;

  DanmakuSettings copyWith({
    bool? enabled,
    bool? followSpeed,
    Set<DanmakuSource>? sources,
    double? opacity,
    double? fontSize,
    double? speedFactor,
    int? maxOnScreen,
    bool? showScroll,
    bool? showTop,
    bool? showBottom,
    double? areaRatio,
    double? density,
    double? topMargin,
    double? bottomMargin,
    double? outlineWidth,
    List<String>? blockedWords,
    String? dandanplayAppId,
    String? dandanplayAppSecret,
  }) {
    return DanmakuSettings(
      enabled: enabled ?? this.enabled,
      followSpeed: followSpeed ?? this.followSpeed,
      sources: sources ?? this.sources,
      opacity: opacity ?? this.opacity,
      fontSize: fontSize ?? this.fontSize,
      speedFactor: speedFactor ?? this.speedFactor,
      maxOnScreen: maxOnScreen ?? this.maxOnScreen,
      showScroll: showScroll ?? this.showScroll,
      showTop: showTop ?? this.showTop,
      showBottom: showBottom ?? this.showBottom,
      areaRatio: areaRatio ?? this.areaRatio,
      density: density ?? this.density,
      topMargin: topMargin ?? this.topMargin,
      bottomMargin: bottomMargin ?? this.bottomMargin,
      outlineWidth: outlineWidth ?? this.outlineWidth,
      blockedWords: blockedWords ?? this.blockedWords,
      dandanplayAppId: dandanplayAppId ?? this.dandanplayAppId,
      dandanplayAppSecret: dandanplayAppSecret ?? this.dandanplayAppSecret,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'followSpeed': followSpeed,
        'sources': sources.map((e) => e.id).toList(),
        'opacity': opacity,
        'fontSize': fontSize,
        'speedFactor': speedFactor,
        'maxOnScreen': maxOnScreen,
        'showScroll': showScroll,
        'showTop': showTop,
        'showBottom': showBottom,
        'areaRatio': areaRatio,
        'density': density,
        'topMargin': topMargin,
        'bottomMargin': bottomMargin,
        'outlineWidth': outlineWidth,
        'blockedWords': blockedWords,
        'dandanplayAppId': dandanplayAppId,
      };

  static DanmakuSettings fromJson(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final sources = <DanmakuSource>{};
      final rawSources = json['sources'];
      if (rawSources is List) {
        for (final id in rawSources) {
          final source = DanmakuSource.parse('$id');
          if (source != null) sources.add(source);
        }
      }
      return DanmakuSettings(
        enabled: json['enabled'] as bool? ?? true,
        followSpeed: json['followSpeed'] as bool? ?? true,
        sources: sources.isEmpty
            ? const {DanmakuSource.server, DanmakuSource.bilibili}
            : sources,
        opacity: (json['opacity'] as num?)?.toDouble() ?? 0.85,
        fontSize: (json['fontSize'] as num?)?.toDouble() ?? 22,
        speedFactor: (json['speedFactor'] as num?)?.toDouble() ?? 1.0,
        maxOnScreen: (json['maxOnScreen'] as num?)?.toInt() ?? 80,
        showScroll: json['showScroll'] as bool? ?? true,
        showTop: json['showTop'] as bool? ?? true,
        showBottom: json['showBottom'] as bool? ?? true,
        areaRatio: (json['areaRatio'] as num?)?.toDouble() ?? 1.0,
        density: (json['density'] as num?)?.toDouble() ?? 1.0,
        topMargin: (json['topMargin'] as num?)?.toDouble() ?? 0,
        bottomMargin: (json['bottomMargin'] as num?)?.toDouble() ?? 0,
        outlineWidth: (json['outlineWidth'] as num?)?.toDouble() ?? 1.2,
        blockedWords: (json['blockedWords'] as List?)
                ?.map((e) => '$e')
                .where((e) => e.trim().isNotEmpty)
                .toList() ??
            const [],
        dandanplayAppId: '${json['dandanplayAppId'] ?? ''}',
        dandanplayAppSecret: '${json['dandanplayAppSecret'] ?? ''}',
      );
    } catch (_) {
      return const DanmakuSettings();
    }
  }

  /// 屏蔽词 → 正则。
  RegExp? get blockedPattern {
    final words = blockedWords.where((e) => e.trim().isNotEmpty).toList();
    if (words.isEmpty) return null;
    return RegExp(words.map(RegExp.escape).join('|'));
  }
}

const String _settingsKey = 'danmaku.settings';

class DanmakuSettingsNotifier extends StateNotifier<DanmakuSettings> {
  DanmakuSettingsNotifier(this._ref) : super(const DanmakuSettings()) {
    ready = _load();
  }

  final Ref _ref;

  static const _secretKey = 'dandanplay.secret';
  late final Future<void> ready;
  bool _migrationFailed = false;

  Future<void> _load() async {
    final dao = _ref.read(settingsDaoProvider);
    final vault = _ref.read(tokenVaultProvider);
    final log = _ref.read(appLoggerProvider);
    try {
      final raw = await dao.get(_settingsKey);
      if (raw == null || raw.isEmpty || !mounted) return;
      final loaded = DanmakuSettings.fromJson(raw);
      state = loaded;
      if (loaded.dandanplayAppSecret.isNotEmpty) {
        // 先确认凭据保存成功，再清理旧设置中的明文。失败时保留原数据。
        await vault.write(_secretKey, loaded.dandanplayAppSecret);
        final legacy = jsonDecode(raw) as Map<String, dynamic>;
        legacy.remove('dandanplayAppSecret');
        await dao.set(_settingsKey, jsonEncode(legacy));
      } else if (loaded.dandanplayAppId.isNotEmpty) {
        final secret = await vault.read(_secretKey);
        if (mounted) state = state.copyWith(dandanplayAppSecret: secret ?? '');
      }
    } catch (_) {
      _migrationFailed = true;
      log.warn('danmaku', '弹幕配置读取或凭据迁移失败，已保留原设置');
    }
  }

  Future<void> _persist(DanmakuSettings next) async {
    if (!mounted) return;
    state = next.copyWith(
      dandanplayAppId: state.dandanplayAppId,
      dandanplayAppSecret: state.dandanplayAppSecret,
    );
    await ready;
    if (!mounted || _migrationFailed) return;
    try {
      await _ref.read(settingsDaoProvider).set(_settingsKey, jsonEncode(state.toJson()));
    } catch (_) {
      if (mounted) _ref.read(appLoggerProvider).warn('danmaku', '保存弹幕设置失败');
    }
  }

  Future<void> toggleEnabled() =>
      _persist(state.copyWith(enabled: !state.enabled));

  Future<void> setEnabled(bool value) =>
      _persist(state.copyWith(enabled: value));

  Future<void> setFollowSpeed(bool value) =>
      _persist(state.copyWith(followSpeed: value));

  Future<void> setSource(DanmakuSource source, bool enabled) {
    final next = Set<DanmakuSource>.from(state.sources);
    if (enabled) {
      next.add(source);
    } else {
      next.remove(source);
    }
    if (next.isEmpty) next.add(DanmakuSource.server);
    return _persist(state.copyWith(sources: next));
  }

  Future<void> setOpacity(double value) =>
      _persist(state.copyWith(opacity: value.clamp(0.2, 1.0)));

  Future<void> setFontSize(double value) =>
      _persist(state.copyWith(fontSize: value.clamp(14, 40)));

  Future<void> setSpeedFactor(double value) =>
      _persist(state.copyWith(speedFactor: value.clamp(0.5, 2.0)));

  Future<void> setMaxOnScreen(int value) =>
      _persist(state.copyWith(maxOnScreen: value.clamp(20, 200)));

  Future<void> setShowScroll(bool value) =>
      _persist(state.copyWith(showScroll: value));

  Future<void> setShowTop(bool value) =>
      _persist(state.copyWith(showTop: value));

  Future<void> setShowBottom(bool value) =>
      _persist(state.copyWith(showBottom: value));

  Future<void> setAreaRatio(double value) =>
      _persist(state.copyWith(areaRatio: value.clamp(0.2, 1.0)));

  Future<void> setDensity(double value) =>
      _persist(state.copyWith(density: value.clamp(0.2, 1.0)));

  Future<void> setTopMargin(double value) =>
      _persist(state.copyWith(topMargin: value.clamp(0, 120)));

  Future<void> setBottomMargin(double value) =>
      _persist(state.copyWith(bottomMargin: value.clamp(0, 120)));

  Future<void> setOutlineWidth(double value) =>
      _persist(state.copyWith(outlineWidth: value.clamp(0, 4)));

  Future<void> setBlockedWords(String raw) {
    final words = raw
        .split(RegExp(r'[\n,，;；]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return _persist(state.copyWith(blockedWords: words));
  }

  Future<void> setDandanplay(String appId, String appSecret) async {
    await ready;
    if (!mounted) return;
    final id = appId.trim();
    final secret = appSecret.trim();
    if (id.isEmpty != secret.isEmpty) {
      throw ArgumentError('请同时填写或清空 AppId 和 AppSecret');
    }
    if (_migrationFailed) throw StateError('请重启后重试凭据迁移');
    final vault = _ref.read(tokenVaultProvider);
    final dao = _ref.read(settingsDaoProvider);
    final oldSecret = state.dandanplayAppSecret;
    Future<void> store(String value) => value.isEmpty
        ? vault.delete(_secretKey) : vault.write(_secretKey, value);
    await store(secret);
    if (secret.isEmpty && await vault.read(_secretKey) != null) {
      throw StateError('未能清除凭据');
    }
    try {
      final next = state.copyWith(dandanplayAppId: id, dandanplayAppSecret: secret);
      await dao.set(_settingsKey, jsonEncode(next.toJson()));
      if (mounted) state = next;
    } catch (_) {
      await store(oldSecret);
      rethrow;
    }
  }
}

final danmakuSettingsProvider =
    StateNotifierProvider<DanmakuSettingsNotifier, DanmakuSettings>((ref) {
  return DanmakuSettingsNotifier(ref);
});
