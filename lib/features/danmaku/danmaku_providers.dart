import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
import '../play/play_providers.dart';
import '../play/data/play_models.dart';
import '../../core/storage/daos.dart';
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
  PlayLine line,
});

final danmakuBundleProvider = FutureProvider.autoDispose
    .family<DanmakuBundle, DanmakuRequest>((ref, request) async {
      final settings = ref.watch(
        danmakuSettingsProvider.select(
          (s) => (
            enabled: s.enabled,
            sources: s.sources,
            dandanplayAppId: s.dandanplayAppId,
            dandanplayAppSecret: s.dandanplayAppSecret,
          ),
        ),
      );
      if (!settings.enabled) {
        return DanmakuBundle.empty;
      }
      final adapter = ref
          .watch(playbackSourcesProvider)
          .forSource(request.summary.source);
      if (adapter == null) return DanmakuBundle.empty;
      final sources = request.line.allowedSources(
        settings.sources,
        adapter.danmaku,
        request.sectionId,
      );
      if (sources.isEmpty) return DanmakuBundle.empty;
      final cid = sources.contains(DanmakuSource.bilibili)
          ? ref
                .watch(episodeMetaProvider(request.internalId).future)
                .then<int?>(
                  (episodes) => episodes[request.episode]?.cid,
                  onError: (_) => null,
                )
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

/// 正值让弹幕延迟显示。按播放站番剧保存，各集共用。
class DanmakuTiming {
  const DanmakuTiming(this.dao, this.id);
  final SettingsDao dao;
  final String id;
  String get _key => 'danmaku.offsetMs.v1:$id';
  int _read(String? value) =>
      (int.tryParse(value ?? '') ?? 0).clamp(-120000, 120000);
  Stream<int> watch() => dao.watch(_key).map(_read).distinct();
  Future<void> adjust(int deltaMs) => dao.update(
    _key,
    (raw) => (_read(raw) + deltaMs).clamp(-120000, 120000).toString(),
  );
  Future<void> reset() => dao.remove(_key);
}

final danmakuOffsetProvider = StreamProvider.autoDispose.family<int, String>(
  (ref, id) => DanmakuTiming(ref.watch(settingsDaoProvider), id).watch(),
);
