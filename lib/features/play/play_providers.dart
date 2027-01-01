import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../../core/security/token_vault.dart';
import '../../core/storage/daos.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
import 'data/cycani_auth.dart';
import 'data/play_models.dart';
import 'data/media_libraries.dart';
import 'data/play_repository.dart';
import 'data/play_sources.dart';
import '../danmaku/data/danmaku_models.dart';

/// 登录态仓库（Windows 凭据管理器），测试里可覆盖。
final tokenVaultProvider = Provider<TokenVault>((ref) => const TokenVault());

final cycaniAuthProvider = Provider<CycaniAuth>((ref) {
  return CycaniAuth(
    ref.watch(apiClientProvider),
    ref.watch(tokenVaultProvider),
    ref.watch(appLoggerProvider),
  );
});

/// 当前登录态：null = 未登录。
class CycaniSessionNotifier extends StateNotifier<CycaniSession?> {
  CycaniSessionNotifier(this._auth) : super(null) {
    _restore();
  }

  final CycaniAuth _auth;

  Future<void> _restore() async {
    final restored = await _auth.restore();
    if (mounted) state = restored;
  }

  Future<void> login(String username, String password) async {
    state = await _auth.login(username, password);
  }

  Future<void> logout() async {
    await _auth.logout();
    state = null;
  }
}

final cycaniSessionProvider =
    StateNotifierProvider<CycaniSessionNotifier, CycaniSession?>((ref) {
  return CycaniSessionNotifier(ref.watch(cycaniAuthProvider));
});

final playRepositoryProvider = Provider<PlayRepository>((ref) {
  return PlayRepository(
    ref.watch(apiClientProvider),
    ref.watch(cycaniAuthProvider),
  );
});

final playbackSourcesProvider = Provider<PlaybackSources>((ref) {
  final catalog = ref.watch(catalogAdaptersProvider);
  final repo = ref.watch(playRepositoryProvider);
  final adapters = [
    for (final a in catalog.where((a) => a.source.guestNative))
      PlaySourceAdapter(
        catalog: a,
        canPlay: (ep) => ep.sectionId.isNotEmpty,
        lines: a.source == CatalogSource.acfun
            ? ref.watch(acFunSourceProvider).lines
            : ref.watch(xdmSourceProvider).lines,
        danmaku: const {DanmakuSource.bilibili},
      ),
    PlaySourceAdapter(
      catalog: catalog.firstWhere((a) => a.source == CatalogSource.cycani),
      canPlay: (ep) => ep.sectionId.isNotEmpty,
      lines: (ep) => repo.linesForSection(ep.sectionId),
      danmaku: const {DanmakuSource.server, DanmakuSource.bilibili},
    ),
  ]..sort((a, b) => a.catalog.priority.compareTo(b.catalog.priority));
  return PlaybackSources(adapters);
});

final mediaLibrariesProvider = StreamProvider<List<MediaLibrary>>((ref) =>
  ref.watch(settingsDaoProvider).watch(MediaLibrary.key).map(MediaLibrary.decode));

final mediaPlanProvider = FutureProvider.autoDispose.family<MediaPlan,String>((ref,id) async{
  final libraries=ref.watch(mediaLibrariesProvider.future);
  final detail=ref.watch(animeDetailProvider(id).future);
  return MediaPlan.load(await libraries,await detail);
});

/// 媒体库不再提供这集时，回到资料页。
Future<String> resumeRoute(WidgetRef ref, String id, int episode) async {
  final encoded = Uri.encodeComponent(id);
  if (id.startsWith('cycani:') || id.startsWith('acfun:') || id.startsWith('xdm:')) return '/watch/$encoded/$episode';
  try {
    final plan = await ref.read(mediaPlanProvider(id).future);
    if (plan.numbers.contains(episode)) return '/watch/$encoded/$episode';
  } catch (_) {}
  return '/bangumi/$encoded';
}

typedef LineRequest = ({CatalogSource source, AnimeEpisode episode});
final playLinesProvider =
    FutureProvider.autoDispose.family<List<PlayLine>, LineRequest>((ref, request) async {
  final adapter = ref.watch(playbackSourcesProvider).forSource(request.source);
  if (adapter == null || !adapter.canPlay(request.episode)) {
    throw StateError('当前播放源未提供这一集');
  }
  final lines = await adapter.lines(request.episode);
  if (lines.isEmpty) throw StateError('未找到可用线路');
  return lines;
});

/// 每次打开都查询当前集，避免复用上次打开时缓存的进度。
Future<int> readResumePosition(HistoryDao dao, String internalId, int episode) async {
  final parts = internalId.split(':');
  if (parts.length != 2 || parts.first.isEmpty) return 0;
  final id = int.tryParse(parts.last);
  if (id == null) return 0;
  final entry = await dao.find(id, episode, source: parts.first);
  return entry?.positionSeconds ?? 0;
}

/// 保存进度。
final saveProgressProvider = Provider<void Function({
  required AnimeSummary? summary,
  required int episode,
  required int positionSeconds,
  required int durationSeconds,
  required String episodeTitle,
})>((ref) {
  final dao = ref.watch(historyDaoProvider);
  final logger = ref.watch(appLoggerProvider);
  return ({
    required AnimeSummary? summary,
    required int episode,
    required int positionSeconds,
    required int durationSeconds,
    required String episodeTitle,
  }) async {
    final resolved = summary;
    if (resolved == null) return;
    final id = int.tryParse(resolved.sourceId);
    if (id == null || positionSeconds <= 0) return;
    try {
      await dao.saveProgress(
        bangumiId: id,
        episode: episode,
        positionSeconds: positionSeconds,
        durationSeconds: durationSeconds,
        title: resolved.title,
        episodeTitle: episodeTitle,
        cover: resolved.cover,
        source: resolved.source.key,
      );
    } catch (e) {
      logger.warn('play', '保存播放进度失败：$e');
    }
  };
});

/// 本地文件播放（拖进来/选文件），与在线源共用播放页。
final localFileProvider = StateProvider<String?>((ref) => null);

/// 登录用户展示名。
String sessionLabel(CycaniSession? session) {
  if (session == null) return '未登录';
  final nick = session.nickname.trim();
  return nick.isEmpty ? session.username : nick;
}

/// 播放偏好：自动连播下一集（默认开）。
///
/// 存在 settings 表（key: play.autoNext），重启后保持。
class AutoNextNotifier extends StateNotifier<bool> {
  AutoNextNotifier(this._ref) : super(true) {
    _load();
  }

  final Ref _ref;
  static const String _key = 'play.autoNext';

  Future<void> _load() async {
    try {
      final raw = await _ref.read(settingsDaoProvider).get(_key);
      if (raw != null && mounted) state = raw == 'true';
    } catch (_) {
      // 读失败就用默认值
    }
  }

  Future<void> set(bool value) async {
    state = value;
    try {
      await _ref.read(settingsDaoProvider).set(_key, value.toString());
    } catch (_) {
      // 写失败不影响本次会话
    }
  }
}

final autoPlayNextProvider =
    StateNotifierProvider<AutoNextNotifier, bool>((ref) {
  return AutoNextNotifier(ref);
});
