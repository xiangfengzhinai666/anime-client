import '../../catalog/data/catalog_models.dart';
import '../../catalog/data/catalog_sources.dart';
import '../../catalog/data/show_links.dart';
import '../../catalog/data/source_match.dart';
import '../../danmaku/data/danmaku_models.dart';
import 'play_models.dart';

typedef EpisodeAddress = ({String id, int episode});

/// 站点负责把自己的分集换成播放地址。临时地址不写入匹配表。
class PlaySourceAdapter {
  const PlaySourceAdapter({
    required this.catalog,
    required this.lines,
    required this.canPlay,
    required this.danmaku,
  });

  final CatalogSourceAdapter catalog;
  final Future<List<PlayLine>> Function(AnimeEpisode) lines;
  final bool Function(AnimeEpisode) canPlay;
  final Set<DanmakuSource> danmaku;
  CatalogSource get source => catalog.source;
}

class PlaybackSources {
  PlaybackSources(Iterable<PlaySourceAdapter> sources)
    : adapters = List.unmodifiable(sources) {
    if (adapters.map((a) => a.source).toSet().length != adapters.length) {
      throw ArgumentError('重复注册播放源');
    }
  }

  final List<PlaySourceAdapter> adapters;

  PlaySourceAdapter? forSource(CatalogSource source) =>
      adapters.where((a) => a.source == source).firstOrNull;

  /// 直播放源和用户选择优先。已绑定但缺集时停止，不静默换到另一部番。
  Future<EpisodeAddress?> resolve({
    required AnimeDetail detail,
    required int episode,
    required ShowLinks links,
    required Future<AnimeDetail> Function(String) lookup,
  }) async {
    final summary = detail.summary;
    if (forSource(summary.source) != null) {
      return (id: summary.id, episode: episode);
    }
    final manual = links.fromCatalog(summary.id);
    if (manual != null) {
      final adapter = forSource(manual.play.source);
      final index = manual.toPlay(episode);
      if (adapter == null || index < 1) return null;
      final target = await lookup(manual.play.id);
      final ep = episodeByIndex(target.episodes, index);
      if (target.summary.id != manual.play.id ||
          ep == null ||
          !adapter.canPlay(ep)) {
        return null;
      }
      return (id: manual.play.id, episode: index);
    }

    final queries = <String>{
      ...titleQueryVariants(summary.title),
      ...titleQueryVariants(detail.originalTitle),
      ...titleQueryVariants(summary.subtitle),
    };
    for (final adapter in adapters) {
      if (adapter.source == CatalogSource.xdm) continue;
      final found = <AnimeSummary>[];
      final checked = <String>{};
      for (final query in queries.take(8)) {
        try {
          final page = await adapter.catalog.search(query, page: 1);
          found.addAll(page.items.where((s) => s.source == adapter.source));
        } catch (_) {
          continue;
        }
        for (final candidate in rankedMatches(summary, found).take(4)) {
          if (!checked.add(candidate.id)) continue;
          // 播放条目已经人工关联了另一部同站番剧时，禁止自动抢占。
          if (links.fromPlay(candidate.id, summary.source) != null) continue;
          try {
            final target = await lookup(candidate.id);
            final ep = episodeByIndex(target.episodes, episode);
            if (target.summary.id == candidate.id &&
                ep != null &&
                adapter.canPlay(ep)) {
              return (id: candidate.id, episode: episode);
            }
          } catch (_) {
            // 单条详情失效不影响其他候选。
          }
        }
      }
    }
    return null;
  }
}
