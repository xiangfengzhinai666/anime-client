import 'anilist_catalog.dart';
import 'bili_catalog.dart';
import 'catalog_models.dart';
import 'cycani_catalog.dart';

/// 搜索 + 详情的适配器签名。
///
/// 以后要接新源，只需要：
/// 1. 写一个客户端（像 [BiliCatalog] 那样有 `search` / `detail`）；
/// 2. 在 [defaultCatalogAdapters] 里加一条，或者通过 `extra` 传进来。
/// 搜索页会自动把新源一起查、一起合并，不需要改搜索逻辑。
typedef CatalogSearchFn = Future<CatalogPage> Function(
  String keyword, {
  required int page,
});
typedef CatalogDetailFn = Future<AnimeDetail> Function(String sourceId);

/// 一个可搜索、可看详情的源。
class CatalogSourceAdapter {
  const CatalogSourceAdapter({
    required this.source,
    required this.search,
    required this.detail,
    this.priority = 100,
  });

  final CatalogSource source;

  /// 关键词搜索（分页）。
  final CatalogSearchFn search;

  /// 按该源的条目 id 拉详情。
  final CatalogDetailFn detail;

  /// 越小越靠前。能直接播放的源应该排前面。
  final int priority;
}

/// 默认注册表：次元城（可直接播）→ B 站 → AniList，再接额外源。
///
/// 顺序即优先级，合并时前面的源优先保留。
List<CatalogSourceAdapter> defaultCatalogAdapters({
  required BiliCatalog bili,
  required AniListCatalog anilist,
  required CycaniCatalog cycani,
  List<CatalogSourceAdapter> extra = const [],
}) {
  return [
    CatalogSourceAdapter(
      source: CatalogSource.cycani,
      priority: 0,
      search: (keyword, {required page}) => cycani.search(keyword, page: page),
      detail: cycani.detail,
    ),
    CatalogSourceAdapter(
      source: CatalogSource.bili,
      priority: 10,
      search: (keyword, {required page}) => bili.search(keyword, page: page),
      detail: bili.detail,
    ),
    CatalogSourceAdapter(
      source: CatalogSource.anilist,
      priority: 20,
      search: (keyword, {required page}) => anilist.search(keyword, page: page),
      detail: anilist.detail,
    ),
    ...extra,
  ];
}
