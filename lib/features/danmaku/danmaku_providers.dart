import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
import '../play/play_providers.dart';
import 'danmaku_settings.dart';
import 'data/danmaku_models.dart';
import 'data/danmaku_repository.dart';

final danmakuRepositoryProvider = Provider<DanmakuRepository>((ref) {
  return DanmakuRepository(
    client: ref.watch(apiClientProvider),
    cache: ref.watch(catalogCacheDaoProvider),
    logger: ref.watch(appLoggerProvider),
  );
});

/// 一集的弹幕（多源合并）。
typedef DanmakuRequest = ({
  String internalId,
  String sectionId,
  int episode,
  AnimeSummary summary,
});

final danmakuBundleProvider =
    FutureProvider.autoDispose.family<DanmakuBundle, DanmakuRequest>((ref, request) async {
  final settings = ref.watch(danmakuSettingsProvider);
  if (!settings.enabled) {
    return DanmakuBundle.empty;
  }
  final adapter = ref.watch(playbackSourcesProvider).forSource(request.summary.source);
  if (adapter == null) return DanmakuBundle.empty;
  final sources = settings.sources.intersection(adapter.danmaku);
  if (request.sectionId.isEmpty) sources.remove(DanmakuSource.server);
  if (sources.isEmpty) return DanmakuBundle.empty;
  final cid = sources.contains(DanmakuSource.bilibili)
      ? ref.watch(episodeMetaProvider(request.internalId).future)
          .then<int?>((episodes) => episodes[request.episode]?.cid, onError: (_) => null)
      : Future<int?>.value(null);
  final repo = ref.watch(danmakuRepositoryProvider);
  return repo.load(
    biliCid: cid,
    sectionId: request.sectionId,
    episodeIndex: request.episode,
    summary: request.summary,
    sources: sources,
    dandanplayAppId: settings.dandanplayAppId,
    dandanplayAppSecret: settings.dandanplayAppSecret,
  );
});
