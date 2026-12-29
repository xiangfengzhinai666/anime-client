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

## 接入可播放站点

1. 确认目录适配器的详情返回真实集号和可解析的分集 ID。当前历史和追番表使用数字站点 ID，非数字 ID 需要先调整存储逻辑。
2. 在 `playbackSourcesProvider` 注册 `PlaySourceAdapter`，复用同一条目录适配器。用 `canPlay` 判断该集是否可解析，`lines` 按需取得新鲜的地址，不能把签名链接写入匹配表。线路名称要稳定、唯一且不包含链接。
3. `danmaku` 声明该站可用来源。次元城的服务端弹幕只接受它自己的分集 ID。单条 `PlayLine.danmaku` 留空继承站点设置，传入空集合可明确禁止弹幕，传入集合只能缩小范围。
4. 验证自动匹配、人工改绑、缺集、鉴权异常、首帧超时、换线续播和来源切换。测试入口见 `test/s7_mapping_test.dart` 和 `test/s7_lines_test.dart`。
