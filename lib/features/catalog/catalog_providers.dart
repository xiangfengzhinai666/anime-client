import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../../core/images/disk_image_cache.dart';
import '../../core/images/cover_cache.dart';
import '../../core/network/api_client.dart';
import '../../core/storage/daos.dart';
import '../play/data/guest_sources.dart';
import 'data/guest_catalog.dart';
import 'data/anilist_catalog.dart';
import 'data/airing_calendar.dart';
import 'data/bili_catalog.dart';
import 'data/bili_episode_matcher.dart';
import 'data/bili_wbi.dart';
import 'data/catalog_merge.dart';
import 'data/catalog_models.dart';
import 'data/catalog_repository.dart';
import 'data/catalog_sources.dart';
import 'data/show_links.dart';
import 'data/cycani_catalog.dart';

/// 网络与元数据层的依赖装配。
///
/// 约定：页面只依赖 `catalogRepositoryProvider` 与下面几个 FutureProvider，
/// 不直接 new 任何 provider / client，换源只改这一处。

final apiClientProvider = Provider<ApiClient>((ref) {
  return ApiClient(logger: ref.watch(appLoggerProvider));
});

final biliWbiProvider = Provider<BiliWbi>((ref) {
  return BiliWbi(ref.watch(apiClientProvider));
});

final biliCatalogProvider = Provider<BiliCatalog>((ref) {
  return BiliCatalog(
    ref.watch(apiClientProvider),
    ref.watch(biliWbiProvider),
  );
});

final anilistCatalogProvider = Provider<AniListCatalog>((ref) {
  return AniListCatalog(ref.watch(apiClientProvider));
});

final cycaniCatalogProvider = Provider<CycaniCatalog>((ref) {
  return CycaniCatalog(ref.watch(apiClientProvider));
});

final catalogCacheDaoProvider = Provider<CatalogCacheDao>((ref) {
  return CatalogCacheDao(ref.watch(appDatabaseProvider));
});

final acfunIndexProvider = FutureProvider<List<AnimeSummary>>((ref) async =>
    AcFunSource.index(await rootBundle.loadString('assets/acfun.json')));

final acFunSourceProvider = Provider((ref) => AcFunSource(
  guestReader(ref.watch(apiClientProvider)), () => ref.read(acfunIndexProvider.future),
));
final xdmSourceProvider = Provider((ref) => XdmSource(guestReader(ref.watch(apiClientProvider))));

final catalogAdaptersProvider = Provider<List<CatalogSourceAdapter>>((ref) {
  return defaultCatalogAdapters(
    extra: [
      ref.watch(acFunSourceProvider).adapter(
        ref.watch(guestFirstProvider.select((value) => value.valueOrNull != false)),
      ),
      ref.watch(xdmSourceProvider).adapter,
    ],
    bili: ref.watch(biliCatalogProvider),
    anilist: ref.watch(anilistCatalogProvider),
    cycani: ref.watch(cycaniCatalogProvider),
  );
});

final catalogRepositoryProvider = Provider<CatalogRepository>((ref) {
  return CatalogRepositoryImpl(
    adapters: ref.watch(catalogAdaptersProvider),
    bili: ref.watch(biliCatalogProvider),
    anilist: ref.watch(anilistCatalogProvider),
    cycani: ref.watch(cycaniCatalogProvider),
    cache: ref.watch(catalogCacheDaoProvider),
    logger: ref.watch(appLoggerProvider),
  );
});

/// B 站分集匹配（弹幕 cid、剧集卡片补图都用它）。
final biliEpisodeMatcherProvider = Provider<BiliEpisodeMatcher>((ref) {
  return BiliEpisodeMatcher(
    ref.watch(biliCatalogProvider),
    ref.watch(catalogCacheDaoProvider),
    ref.watch(appLoggerProvider),
  );
});

/// 卡片和弹幕共享同一个集号到 B 站分集的映射。
final episodeMetaProvider =
    FutureProvider.autoDispose.family<Map<int, AnimeEpisode>, String>((ref, id) async {
  final linksFuture = ref.watch(showLinksProvider.future);
  final detailFuture = ref.watch(animeDetailProvider(id).future);
  final matcher = ref.watch(biliEpisodeMatcherProvider);
  final repo = ref.watch(catalogRepositoryProvider);
  final detail = await detailFuture;
  if (detail.summary.source == CatalogSource.bili) return const {};
  final links = await linksFuture;
  final pinned = links.fromPlay(id, CatalogSource.bili);
  if (pinned != null) {
    final target = await repo.detail(pinned.catalog.id);
    if (target.summary.id != pinned.catalog.id) return const {};
    return alignEpisodes(detail.episodes, target.episodes, shift: pinned.shift);
  }
  if (detail.summary.source != CatalogSource.cycani) return const {};
  final episodes = await matcher.match(detail.summary);
  return alignEpisodes(detail.episodes, episodes ?? const []);
});

final diskImageCacheProvider = Provider<CoverCache>((ref) {
  return DiskImageCache(
    client: ref.watch(apiClientProvider),
    logger: ref.watch(appLoggerProvider),
  );
});

final airingCalendarProvider = Provider<AiringCalendar?>((ref) {
  if (ref.watch(catalogRepositoryProvider) is! CatalogRepositoryImpl) return null;
  return AiringCalendar(ref.watch(apiClientProvider), ref.watch(catalogCacheDaoProvider));
});

/// 首页和周表共用请求，只有首页截取前 12 部。
typedef WeekSnapshot = ({List<AnimeSummary> items, DateTime fetched, bool offline});

final weeklyProvider = FutureProvider<WeekSnapshot>((ref) async {
  const cacheKey = 'airing.weekly.v3';
  final repo = ref.watch(catalogRepositoryProvider);
  final cache = ref.watch(catalogCacheDaoProvider);
  final calendar = ref.watch(airingCalendarProvider);
  final links = calendar == null ? null : ref.watch(showLinksProvider.future);
  final now = DateTime.now().toUtc().add(const Duration(hours: 8));
  final midnight = DateTime.utc(now.year, now.month, now.day + 1);
  final untilMidnight = midnight.difference(now);
  const interval = Duration(minutes: 30);
  final timer = Timer(untilMidnight < interval ? untilMidnight : interval, ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  try {
    final mapping = await links;
    final primary = Future.sync(() => repo.seasonNow(limit: 1000)).then((p) => p.items);
    final items = calendar == null ? await primary : await calendar.load(primary, mapping!);
    if (items.isEmpty) throw StateError('未获取到本周排期');
    final fetched = DateTime.now().toUtc();
    try {
      await cache.put(cacheKey, {
        'fetched': fetched.toIso8601String(),
        'items': items.map((item) => item.toJson()).toList(),
      });
    } catch (_) {
      // 缓存写入失败不阻塞本次结果。
    }
    return (items: items, fetched: fetched, offline: false);
  } catch (_) {
    final saved = await cache.get(cacheKey, ttl: const Duration(days: 7));
    if (saved == null) rethrow;
    final items = (saved['items'] as List)
        .map((e) => AnimeSummary.fromJson(e as Map<String,dynamic>)).toList();
    return (items: items, fetched: DateTime.parse(saved['fetched'] as String), offline: true);
  }
});

final homeSeasonProvider = FutureProvider<CatalogPage>((ref) async {
  final week = await ref.watch(weeklyProvider.future);
  final ongoing = week.items.where((e) => e.scheduled).toList();
  return CatalogPage(items: ongoing.take(12).toList(), page: 1,
    hasMore: ongoing.length > 12, source: CatalogSource.cycani);
});

/// 首页：热门推荐（按追番人数，含连载）。
final homePopularProvider = FutureProvider<CatalogPage>((ref) {
  return ref.watch(catalogRepositoryProvider).browse(
        page: 1,
        pageSize: 12,
        order: '3',
      );
});

/// 首页：日漫老番（已完结），**每天随机**抽取。
///
/// 取 B 站 `is_finish=1 & order=1`（这一维出来的多是犬夜叉/超电磁炮/刀剑神域这类
/// 真正的老番，而不是按"追番人数"排在前的当季热门），抓 3 页约 72 部，
/// 同系列去重后按「当天日期」做种子洗牌 —— 同一天打开看到的结果稳定，跨天就换一批。
final homeClassicProvider = FutureProvider<CatalogPage>((ref) async {
  final repo = ref.watch(catalogRepositoryProvider);

  final pages = await Future.wait([
    for (var page = 1; page <= 3; page++)
      repo.browse(page: page, pageSize: 24, isFinish: 1, order: '1'),
  ]);

  final all = <AnimeSummary>[];
  for (final page in pages) {
    all.addAll(page.items);
  }

  final distinct = CatalogMerger.distinctSeries(all);
  // 以日期为种子：同一天内稳定，跨天自动换一批
  final now = DateTime.now();
  final seed = now.year * 10000 + now.month * 100 + now.day;
  distinct.shuffle(Random(seed));

  return CatalogPage(items: distinct, page: 1, hasMore: false);
});

/// 卡片上的"更新至第 N 话"（仅次元城有数据）。
final animeProgressProvider =
    FutureProvider.family<int?, String>((ref, internalId) {
  return ref.watch(catalogRepositoryProvider).progressOf(internalId);
});

/// 详情：按 `source:id` 拉取并缓存。
final animeDetailProvider =
    FutureProvider.family<AnimeDetail, String>((ref, internalId) {
  // 读取偏好会改变搜索排序。不要让冷启动时到达的偏好打断进行中的详情请求。
  return ref.read(catalogRepositoryProvider).detail(internalId);
});

/// 详情补充：用 AniList 补角色/简介，失败返回 null。
final animeEnrichmentProvider =
    FutureProvider.family<AnimeDetail?, String>((ref, internalId) async {
  final detail = await ref.watch(animeDetailProvider(internalId).future);
  return ref.watch(catalogRepositoryProvider).enrich(detail);
});

/// 搜索分页状态的参数对象（用于 family 缓存）。
class SearchQuery {
  const SearchQuery(this.keyword, this.page);

  final String keyword;
  final int page;

  @override
  bool operator ==(Object other) =>
      other is SearchQuery && other.keyword == keyword && other.page == page;

  @override
  int get hashCode => Object.hash(keyword, page);
}

final searchPageProvider =
    FutureProvider.family<CatalogPage, SearchQuery>((ref, query) {
  return ref.watch(catalogRepositoryProvider).search(
        query.keyword,
        page: query.page,
      );
});
