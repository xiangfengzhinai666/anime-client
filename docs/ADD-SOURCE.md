# 怎么加一个新的番剧源

搜索/详情已经改成**适配器注册表**，加源不用动搜索逻辑。

## 1. 写一个客户端

参考 `lib/features/catalog/data/cycani_catalog.dart`，实现两个方法：

```dart
class FooCatalog {
  Future<CatalogPage> search(String keyword, {int page = 1, int pageSize = 20});
  Future<AnimeDetail> detail(String sourceId);
}
```

返回的 `AnimeSummary` 里 `sourceId` 要能在 `detail()` 里反查到详情。

## 2. 在枚举里加一个源

`lib/features/catalog/data/catalog_models.dart`：

```dart
enum CatalogSource {
  bili('bili', 'B站'),
  anilist('anilist', 'AniList'),
  cycani('cycani', '次元城'),
  foo('foo', 'Foo站'),   // ← 新增
}
```

## 3. 注册适配器

`lib/features/catalog/data/catalog_sources.dart` 的
`defaultCatalogAdapters()` 里加一条（`priority` 越小越靠前，能直接播放的源排前面）：

```dart
CatalogSourceAdapter(
  source: CatalogSource.foo,
  priority: 30,
  search: (keyword, {required page}) => foo.search(keyword, page: page),
  detail: foo.detail,
),
```

或者从外部传 `extra`（适合做成插件/可选源）：

```dart
defaultCatalogAdapters(
  bili: bili, anilist: anilist, cycani: cycani,
  extra: [myFooAdapter],
)
```

## 4. 完事

搜索页会自动：

- 把新源一起并发查询（单个源失败不影响其它源）
- 按 priority 合并、去重
- 副标题/结果说明自动列出新源的名称（不用改文案）
- 详情页走同一个适配器

## 现有源

| 源 | priority | 能直接播 | 备注 |
|---|---|---|---|
| 次元城 | 0 | ✅ | 中文标题，播放地址由它提供 |
| B 站 | 10 | ❌（靠自动找源） | 老番索引、日文原名桥接 |
| AniList | 20 | ❌（靠自动找源） | 补季、西文标题 |

## 注意

- 新源如果**没有播放地址**，详情页点播放会走「自动找源」，不会报错；
- 弹幕源和播放源是两套注册表：加了播放源之后，弹幕要不要跟着加见 `danmaku_repository.dart`。
