import 'dart:convert';

import '../../../core/network/api_client.dart';
import '../../catalog/data/catalog_models.dart';
import '../../catalog/data/catalog_sources.dart';
import 'play_models.dart';

typedef GuestReader = Future<String> Function(Uri);

GuestReader guestReader(ApiClient client) => (uri) async {
  for (var attempt = 0; ; attempt++) {
    try {
      final bytes = await client.getBytes(
        uri.toString(),
        headers: const {'Accept': 'text/html'},
      );
      if (bytes.length > 3 * 1024 * 1024) throw const FormatException('页面过大');
      return utf8.decode(bytes);
    } on ApiException catch (e) {
      // 仅重试一次短暂网络故障。限流、权限及地区限制交给用户处理。
      if (attempt == 0 && e.retryable && e.statusCode != 429) {
        await Future<void>.delayed(client.retryDelay);
        continue;
      }
      final site = uri.host == 'www.acfun.cn' ? 'AcFun' : 'XDM';
      final reason = switch (e.statusCode) {
        401 || 403 => '站点拒绝访问，请尝试其他播放源',
        429 => '请求过于频繁，请稍后重试',
        _ => e.userMessage,
      };
      throw ApiException('$site · $reason', statusCode: e.statusCode);
    }
  }
};

String _id(Object? value) {
  if (!RegExp(r'^[1-9]\d{0,11}$').hasMatch('$value')) {
    throw const FormatException('无效的番剧或分集编号');
  }
  return '$value';
}

List<String> _ids(AnimeEpisode ep, int count) {
  final ids = ep.sectionId.split(':').map(_id).toList();
  if (ids.length != count) throw const FormatException('分集编号不完整');
  return ids;
}

int? _index(Object? name) {
  if (name == '第十一话') return 11;
  final m = RegExp(r'^第\s*0*([1-9]\d{0,3})\s*[集话話](?:完结)?$')
      .firstMatch('$name');
  return m == null ? null : int.parse(m[1]!);
}

List<AnimeEpisode> _unique(List<AnimeEpisode> items) {
  final seen = <int>{};
  final duplicates = {
    for (final e in items)
      if (!seen.add(e.index)) e.index,
  };
  return items
    ..removeWhere((e) => duplicates.contains(e.index))
    ..sort((a, b) => a.index.compareTo(b.index));
}

String? _allowed(Object? value, Set<String> hosts, [String suffix = '']) {
  if (value is! String || RegExp(r'[\x00-\x20\\\x7f]').hasMatch(value)) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      !hosts.contains(uri.host) ||
      uri.authority != uri.host ||
      uri.hasFragment ||
      !uri.path.endsWith(suffix)) {
    return null;
  }
  return value;
}

dynamic _json(String value) {
  try {
    return jsonDecode(value);
  } on FormatException {
    throw const FormatException('播放站点的页面格式已变更');
  }
}

/// 片单只保存索引。详情和播放页分别核对免费状态，临时地址只在播放时读取。
class AcFunSource {
  const AcFunSource(this.read, this.catalog);
  final GuestReader read;
  final Future<List<AnimeSummary>> Function() catalog;
  static const source = CatalogSource.acfun;
  static const _images = {'imgs.aixifan.com'};
  static const _hosts = {
    'tx-safety-video.acfun.cn',
    'ali-safety-video.acfun.cn',
  };

  static List<AnimeSummary> index(String text) => [
    for (final row in _json(text) as List)
      AnimeSummary(
        source: source,
        sourceId: _id(row[0]),
        title: row[1] as String,
        cover: _allowed('https://imgs.aixifan.com/${row[2]}', _images) ?? '',
        status: '免费 ${row[3]} / ${row[4]} 集',
        totalEpisodes: row[4] as int,
      ),
  ];

  static List<AnimeSummary> matches(List<AnimeSummary> all, String keyword) {
    final key = TitleMatcher.normalize(keyword);
    if (keyword.trim().isEmpty) return all;
    return all
        .where(
          (s) =>
              key.isNotEmpty && TitleMatcher.normalize(s.title).contains(key),
        )
        .toList();
  }

  CatalogSourceAdapter adapter(bool first) => CatalogSourceAdapter(
    source: source,
    priority: first ? -10 : 5,
    detail: detail,
    search: (keyword, {required page}) async => CatalogPage(
      source: source,
      page: page,
      items: page == 1 ? matches(await catalog(), keyword) : const [],
      hasMore: false,
    ),
  );

  Map _data(String text, String name) {
    final prefix = 'window.$name =';
    final offset = text.indexOf(prefix);
    if (offset < 0) throw const FormatException('AcFun 页面缺少番剧信息');
    final start = offset + prefix.length;
    final end = text.indexOf('\n', start);
    final raw = text.substring(start, end < 0 ? null : end).trim();
    return _json(raw.endsWith(';') ? raw.substring(0, raw.length - 1) : raw)
        as Map;
  }

  bool _free(Map data) =>
      data['needPay'] == false && data['paymentType']?['value'] == 0;

  Future<AnimeDetail> detail(String id) async {
    final text = await read(Uri.https('www.acfun.cn', '/bangumi/aa${_id(id)}'));
    final show = _data(text, 'bangumiData');
    final list = _data(text, 'bangumiList');
    if (show['online'] != 1 ||
        '${show['bangumiId']}' != id ||
        list['result'] != 0) {
      throw StateError('AcFun 番剧已下架或信息不匹配');
    }
    final items = <AnimeEpisode>[];
    final numbers = <int>{};
    for (final e in list['items'] as List) {
      final n = _index(e['episodeName']);
      if (n == null || '${e['bangumiId']}' != id) continue;
      numbers.add(n);
      if (!_free(e)) continue;
      final title = (e['title'] as String?)?.trim() ?? '';
      items.add(
        AnimeEpisode(
          index: n,
          title: title.isEmpty ? '第$n集' : title,
          sectionId: '$id:${_id(e['itemId'])}:${_id(e['videoId'])}',
        ),
      );
    }
    final eps = _unique(items);
    return AnimeDetail(
      summary: AnimeSummary(
        source: source,
        sourceId: id,
        title: show['bangumiTitle'] as String,
        cover: _allowed(show['bangumiCoverImageV'], _images) ?? '',
        status: '免费 ${eps.length} / ${numbers.length} 集',
        totalEpisodes: numbers.length,
      ),
      episodes: eps,
      synopsis: show['bangumiIntro'] as String? ?? '',
      fetchedAt: DateTime.now(),
    );
  }

  Future<List<PlayLine>> lines(AnimeEpisode ep) async {
    final [id, item, video] = _ids(ep, 3);
    final page = Uri.https('www.acfun.cn', '/bangumi/aa${id}_0_$item');
    final show = _data(await read(page), 'bangumiData');
    final info = show['currentVideoInfo'];
    if (!_free(show) ||
        show['online'] != 1 ||
        '${show['bangumiId']}' != id ||
        '${show['itemId']}' != item ||
        '${show['videoId']}' != video ||
        _index(show['episodeName']) != ep.index ||
        info is! Map ||
        '${info['id']}' != video ||
        info['ksPlayJson'] is! String) {
      throw StateError('AcFun 本集未开放免费播放或分集不匹配');
    }
    final groups = _json(info['ksPlayJson'] as String)['adaptationSet'] as List;
    final lines = <String, PlayLine>{};
    for (final q in ['720P', '540P', '1080P', '360P']) {
      for (final g in groups) {
        for (final rep in g['representation'] as List) {
          if (rep['qualityLabel'] != q) continue;
          final candidates = [rep['url'], ...?rep['backupUrl'] as List?];
          for (final (i, value) in candidates.indexed) {
            final url = _allowed(value, _hosts, '.m3u8');
            if (url == null) continue;
            lines[url] = PlayLine.guestHls(
              name: 'AcFun · $q · ${i == 0 ? '主线' : '备用'}',
              url: url,
              page: page.toString(),
            );
            if (lines.length == 6) return lines.values.toList();
          }
        }
      }
    }
    return lines.values.toList();
  }
}

/// 仅解引用页面 JSON 表里的已知字段，不运行页面脚本。
class _Table {
  _Table(this.values);
  final List values;
  static _Table parse(String html) {
    final tag = RegExp(r'<script[^>]*\bid="__NUXT_DATA__"[^>]*>')
        .firstMatch(html);
    final end = tag == null ? -1 : html.indexOf('</script>', tag.end);
    if (tag == null || end < 0) throw const FormatException('XDM 页面缺少番剧信息');
    return _Table(_json(html.substring(tag.end, end)) as List);
  }

  dynamic at(dynamic i) =>
      i is int && i > 0 && i < values.length ? values[i] : null;
  dynamic field(Map row, String key) => at(row[key]);
  Map? entry(String key) {
    final data = field(at(values.first[1]) as Map, 'data');
    return field(at(data[1]) as Map, key) as Map?;
  }

  Iterable<Map> rows(Map row, String key) sync* {
    final refs = field(row, key);
    if (refs is! List) return;
    for (final i in refs) {
      final child = at(i);
      if (child is Map) yield child;
    }
  }

  AnimeSummary? summary(Map row) {
    final category = field(row, 'category');
    final title = field(row, 'title');
    if (category is! String ||
        !category.contains('动漫') ||
        title is! String ||
        title.trim().isEmpty) {
      return null;
    }
    return AnimeSummary(
      source: CatalogSource.xdm,
      sourceId: _id(field(row, 'id')),
      title: title,
      year: int.tryParse('${field(row, 'year')}'),
      status: field(row, 'remarks') as String? ?? '',
      cover: _allowed(field(row, 'cover_url'), const {'img3.xdmdm.com'}) ?? '',
    );
  }
}

/// 第三方源，仅用户单独选中时请求。仅支持已验证的直播放线路。
class XdmSource {
  const XdmSource(this.read);
  final GuestReader read;
  static const _host = 'xdmdm.com';
  CatalogSourceAdapter get adapter => CatalogSourceAdapter(
    source: CatalogSource.xdm,
    search: search,
    detail: detail,
  );

  Future<CatalogPage> search(String keyword, {required int page}) async {
    final q = keyword.trim();
    final items = <AnimeSummary>[];
    if (page == 1 && q.isNotEmpty) {
      final data = _Table.parse(
        await read(Uri.https(_host, '/search', {'q': q})),
      );
      final result = data.entry('search-$q-');
      if (result == null) throw StateError('XDM 未返回有效搜索结果');
      for (final row in data.rows(result, 'items')) {
        final item = data.summary(row);
        if (item != null) items.add(item);
      }
    }
    return CatalogPage(
      source: CatalogSource.xdm,
      items: items,
      page: page,
      hasMore: false,
    );
  }

  Future<AnimeDetail> detail(String id) async {
    final data = _Table.parse(
      await read(Uri.https(_host, '/videos/${_id(id)}')),
    );
    final show = data.entry('video-$id');
    final summary = show == null ? null : data.summary(show);
    if (show == null || summary == null || summary.sourceId != id) {
      throw StateError('XDM 番剧不匹配');
    }
    final items = <AnimeEpisode>[];
    for (final line in data.rows(show, 'lines')) {
      if (data.field(line, 'name') != 'jsm3u8' ||
          data.field(line, 'source_type') != 'jszy') {
        continue;
      }
      for (final row in data.rows(line, 'episodes')) {
        final n = _index(data.field(row, 'name'));
        if (n != null) {
          items.add(
            AnimeEpisode(
              index: n,
              title: '第 $n 集',
              sectionId: '$id:${_id(data.field(row, 'id'))}',
            ),
          );
        }
      }
    }
    final eps = _unique(items);
    if (eps.isEmpty) throw StateError('XDM 暂无支持的播放线路');
    return AnimeDetail(
      summary: summary,
      episodes: eps,
      synopsis: data.field(show, 'description') as String? ?? '',
      fetchedAt: DateTime.now(),
    );
  }

  Future<List<PlayLine>> lines(AnimeEpisode ep) async {
    final [id, item] = _ids(ep, 2);
    final page = Uri.https(_host, '/watch/$item');
    final data = _Table.parse(await read(page));
    final e = data.entry('episode-$item');
    if (e == null ||
        '${data.field(e, 'id')}' != item ||
        '${data.field(e, 'video_id')}' != id ||
        _index(data.field(e, 'name')) != ep.index ||
        data.field(e, 'line') != 'jsm3u8' ||
        data.field(e, 'source_type') != 'jszy') {
      throw StateError('XDM 分集或线路不匹配');
    }
    final url = _allowed(data.field(e, 'url'), const {
      'vv.jisuzyv.com',
    }, '/index.m3u8');
    if (url == null) throw StateError('XDM 本集暂无可用线路');
    return [
      PlayLine.guestHls(name: 'XDM · 极速', url: url, page: page.toString()),
    ];
  }
}
