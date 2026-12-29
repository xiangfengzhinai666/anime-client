import '../../../core/logging/app_logger.dart';
import '../../../core/network/api_client.dart';
import '../../../core/storage/daos.dart';
import '../../catalog/data/catalog_models.dart';
import '../../catalog/data/cycani_catalog.dart';
import 'danmaku_models.dart';

/// 弹幕数据层：按需从多个源拉取并合并。
///
/// 源的能力现状：
/// - [DanmakuSource.server]：次元城自带弹幕（无需登录，实测一集约 600 条）；
/// - [DanmakuSource.bilibili]：用标题匹配 B 站番剧，再按集号取 cid，拉公开弹幕 XML；
/// - [DanmakuSource.bilibiliHkTw]：需要港澳台季 id，目前依赖弹弹play 或后续逆向；
/// - [DanmakuSource.tencent]：需要 vid，暂缓；
/// - [DanmakuSource.dandanplay]：需要 developer appId/appSecret（用户配置）。
class DanmakuRepository {
  DanmakuRepository({
    required ApiClient client,
    required CatalogCacheDao cache,
    required AppLogger logger,
  })  : _client = client,
        _cache = cache,
        _logger = logger;



  final ApiClient _client;
  final CatalogCacheDao _cache;
  final AppLogger _logger;

  static const Duration _ttl = Duration(hours: 24);

  /// 拉取一集的多源弹幕。
  ///
  /// B 站 CID 与详情卡片共享映射，服务端弹幕使用源站分集 ID。
  Future<DanmakuBundle> load({
    required Future<int?> biliCid,
    required String sectionId,
    required int episodeIndex,
    required AnimeSummary summary,
    required Set<DanmakuSource> sources,
    String? dandanplayAppId,
    String? dandanplayAppSecret,
  }) async {
    final failed = <DanmakuSource>{};
    final merged = <DanmakuItem>[];
    final seen = <String>{};

    void absorb(List<DanmakuItem> items) {
      for (final item in items) {
        final key = '${item.timeMs}|${item.text}';
        if (seen.add(key)) merged.add(item);
      }
    }

    for (final source in sources) {
      _logger.debug('danmaku', '开始拉取 ${source.label}');
      try {
        final items = await _loadOne(
          source: source,
          biliCid: biliCid,
          sectionId: sectionId,
          episodeIndex: episodeIndex,
          summary: summary,
          appId: dandanplayAppId,
          appSecret: dandanplayAppSecret,
        );
        _logger.debug('danmaku', '${source.label} 返回 ${items.length} 条');
        if (items.isEmpty) {
          failed.add(source);
        } else {
          absorb(items);
        }
      } catch (e) {
        _logger.warn('danmaku', '${source.label} 拉取失败：$e');
        failed.add(source);
      }
    }

    merged.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return DanmakuBundle(items: merged, failedSources: failed);
  }

  Future<List<DanmakuItem>> _loadOne({
    required DanmakuSource source,
    required Future<int?> biliCid,
    required String sectionId,
    required int episodeIndex,
    required AnimeSummary summary,
    String? appId,
    String? appSecret,
  }) async {
    switch (source) {
      case DanmakuSource.server:
        return _loadCycani(sectionId);
      case DanmakuSource.bilibili:
        final cid = await biliCid;
        if (cid == null || cid <= 0) return const [];
        return _loadBilibili(cid);
      case DanmakuSource.bilibiliHkTw:
        return const [];
      case DanmakuSource.dandanplay:
        return _loadDandanplay(
            summary.title, episodeIndex, appId, appSecret);
      case DanmakuSource.tencent:
        return const [];
    }
  }

  // ---------------------------------------------------------------- 次元城

  Future<List<DanmakuItem>> _loadCycani(String sectionId) async {
    final cacheKey = 'danmaku:cycani:$sectionId';
    final cached = await _cache.get(cacheKey, ttl: _ttl);
    if (cached != null) {
      final raw = cached['items'];
      if (raw is String) return DanmakuItem.decodeList(raw);
    }

    final all = <DanmakuItem>[];
    var page = 1;
    while (page <= 20) {
      final json = await _client.getJson(
        '${CycaniCatalog.base}/api/sections/$sectionId/danmaku',
        query: {'page': page, 'page_size': 200},
        headers: CycaniCatalog.appHeaders,
        tag: 'cycani-danmaku',
      );
      final data = json['data'];
      if (data is! Map) break;
      final items = data['items'];
      if (items is! List || items.isEmpty) break;

      all.addAll(parseCycaniDanmaku(items));
      final count = (data['count'] as num?)?.toInt() ?? all.length;
      if (all.length >= count || items.length < 200) break;
      page++;
    }

    if (all.isNotEmpty) {
      await _cache.put(cacheKey, {'items': DanmakuItem.encodeList(all)});
    }
    return all;
  }

  // ---------------------------------------------------------------- B 站

  Future<List<DanmakuItem>> _loadBilibili(int cid) async {
    const source = DanmakuSource.bilibili;
    final cacheKey = 'danmaku:bili:$cid';
    final cached = await _cache.get(cacheKey, ttl: _ttl);
    if (cached != null) {
      final raw = cached['items'];
      if (raw is String) return DanmakuItem.decodeList(raw);
    }

    final bytes = await _client.getBytes(
      'https://api.bilibili.com/x/v1/dm/list.so?oid=$cid',
      headers: const {'Referer': 'https://www.bilibili.com/'},
    );
    final xml = decodeDanmakuBytes(bytes);
    final items = parseBilibiliDanmakuXml(xml, source: source);
    if (items.isNotEmpty) {
      await _cache.put(cacheKey, {'items': DanmakuItem.encodeList(items)});
    }
    return items;
  }

  // ---------------------------------------------------------------- 弹弹play

  Future<List<DanmakuItem>> _loadDandanplay(
    String title,
    int episodeIndex,
    String? appId,
    String? appSecret,
  ) async {
    if (appId == null || appId.isEmpty || appSecret == null || appSecret.isEmpty) {
      return const [];
    }
    // 具体签名与解析在拿到 key 后补全（见 S4 报告）
    return const [];
  }
}
