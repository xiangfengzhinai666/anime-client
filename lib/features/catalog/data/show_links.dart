import 'dart:convert';

import '../../../core/storage/daos.dart';
import 'catalog_models.dart';

/// 用一对实际集号定义对应关系。资料站的集号 + shift = 播放站的集号。
class ShowLink {
  const ShowLink({
    required this.catalog,
    required this.play,
    required this.catalogEpisode,
    required this.playEpisode,
  });

  final AnimeSummary catalog;
  final AnimeSummary play;
  final int catalogEpisode;
  final int playEpisode;
  int get shift => playEpisode - catalogEpisode;

  (String, int) get destination => (play.id, shift);
  int toPlay(int episode) => episode + shift;
  int toCatalog(int episode) => episode - shift;

  /// 一个资料条目只对应一个播放条目，一个播放条目每种资料源只选一个。
  bool overlaps(ShowLink other) =>
      catalog.id == other.catalog.id ||
      (play.id == other.play.id && catalog.source == other.catalog.source);

  bool get valid =>
      catalog.source != play.source &&
      catalog.sourceId.trim().isNotEmpty &&
      play.sourceId.trim().isNotEmpty &&
      catalogEpisode > 0 &&
      playEpisode > 0;

  Map<String, dynamic> toJson() => {
    'catalog': catalog.toJson(),
    'play': play.toJson(),
    'catalogEpisode': catalogEpisode,
    'playEpisode': playEpisode,
  };

  factory ShowLink.fromJson(Map<String, dynamic> json) {
    AnimeSummary summary(String key) {
      final raw = json[key] as Map<String, dynamic>;
      if (!CatalogSource.values.any((s) => s.key == raw['source']) ||
          raw['sourceId'] == null) {
        throw const FormatException('未知来源');
      }
      return AnimeSummary.fromJson(raw);
    }

    final result = ShowLink(
      catalog: summary('catalog'),
      play: summary('play'),
      catalogEpisode: json['catalogEpisode'] as int,
      playEpisode: json['playEpisode'] as int,
    );
    if (!result.valid) throw const FormatException('匹配无效');
    return result;
  }
}

/// 只共享用户确认过的身份。取消关联不会改写历史、追番或站点原始 ID。
class ShowLinks {
  const ShowLinks([this.items = const []]);
  final List<ShowLink> items;

  ShowLink? fromCatalog(String id) =>
      items.where((item) => item.catalog.id == id).firstOrNull;

  ShowLink? fromPlay(String id, CatalogSource catalog) => items
      .where((item) => item.play.id == id && item.catalog.source == catalog)
      .firstOrNull;

  String canonical(String id) => fromCatalog(id)?.play.id ?? id;

  Set<String> members(String id) {
    final key = canonical(id);
    return {
      key,
      for (final item in items)
        if (item.play.id == key) item.catalog.id,
    };
  }

  ShowLinks bind(ShowLink link) {
    if (!link.valid ||
        items.any(
          (e) => e.play.id == link.catalog.id || e.catalog.id == link.play.id,
        )) {
      throw const FormatException('无效或循环的番剧关联');
    }
    return ShowLinks([...items.where((item) => !link.overlaps(item)), link]);
  }

  ShowLinks unlink(String catalogId) =>
      ShowLinks(items.where((e) => e.catalog.id != catalogId).toList());

  String encode() => jsonEncode(items.map((e) => e.toJson()).toList());

  static ShowLinks decode(String? raw) {
    if (raw == null || raw.isEmpty) return const ShowLinks();
    final rows = jsonDecode(raw) as List;
    return ShowLinks([
      for (final row in rows) ShowLink.fromJson(row as Map<String, dynamic>),
    ]);
  }
}

class ShowLinkStore {
  const ShowLinkStore(this.dao);
  final SettingsDao dao;
  static const key = 'catalog.manualLinks.v1';
  Stream<ShowLinks> watch() => dao.watch(key).map(ShowLinks.decode);
  Future<ShowLinks> read() async => ShowLinks.decode(await dao.get(key));

  Future<void> save(ShowLink link) =>
      dao.update(key, (raw) => ShowLinks.decode(raw).bind(link).encode());

  Future<void> remove(ShowLink link) => dao.update(key, (raw) {
    final current = ShowLinks.decode(raw);
    if (current.fromCatalog(link.catalog.id)?.destination != link.destination) {
      throw StateError('匹配已变更，请重新打开');
    }
    return current.unlink(link.catalog.id).encode();
  });
}

/// 只保留播放站实际存在的集数，缺少的 CID 不借用相邻集数。
Map<int, AnimeEpisode> alignEpisodes(
  List<AnimeEpisode> playable,
  List<AnimeEpisode> catalog, {
  int shift = 0,
}) {
  final allowed = playable.map((e) => e.index).toSet();
  return {
    for (final ep in catalog)
      if (allowed.contains(ep.index + shift)) ep.index + shift: ep,
  };
}
