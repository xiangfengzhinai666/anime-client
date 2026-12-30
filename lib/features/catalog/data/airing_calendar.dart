import 'dart:async';
import 'dart:convert';

import '../../../core/constants/app_info.dart';
import '../../../core/network/api_client.dart';
import '../../../core/storage/daos.dart';
import 'airing_info.dart';
import 'airing_titles.dart';
import 'anilist_catalog.dart';
import 'catalog_models.dart';
import 'show_links.dart';

typedef JsonRow = Map<String, dynamic>;
List<JsonRow> _rows(Object? input) =>
    input is List ? input.whereType<JsonRow>().toList() : [];
DateTime? _date(Object? data) {
  if (data is! Map ||
      data['year'] is! int ||
      data['month'] is! int ||
      data['day'] is! int) {
    return null;
  }
  return DateTime.utc(data['year'], data['month'], data['day']);
}

String _key(String title) =>
    TitleMatcher.normalize(title).replaceAll(RegExp(r'[～~‧、。：！？，／「」『』★☆]'), '');
int _stamp(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

/// 每次取两站的批量数据。只缓存原始公开目录，不缓存用户的匹配结果。
class AiringCalendar {
  AiringCalendar(this.client, this.cache);
  final ApiClient client;
  final CatalogCacheDao cache;
  static const query = r'''
query ($page: Int!, $after: FuzzyDateInt!, $before: FuzzyDateInt!) {
  active: Page(page:$page,perPage:50) { pageInfo {hasNextPage} media(type:ANIME,isAdult:false,countryOfOrigin:"JP",format_in:[TV,TV_SHORT,ONA],status_in:[RELEASING,HIATUS],sort:POPULARITY_DESC) {...show} }
  ended: Page(page:$page,perPage:50) { pageInfo {hasNextPage} media(type:ANIME,isAdult:false,countryOfOrigin:"JP",format_in:[TV,TV_SHORT,ONA],status:FINISHED,endDate_greater:$after,sort:END_DATE_DESC) {...show} }
  upcoming: Page(page:$page,perPage:15) { pageInfo {hasNextPage} media(type:ANIME,isAdult:false,countryOfOrigin:"JP",format_in:[TV,TV_SHORT,ONA],status:NOT_YET_RELEASED,startDate_lesser:$before,sort:POPULARITY_DESC) {...show} }
}
fragment show on Media { id title { native english romaji } synonyms status episodes startDate {year month day} endDate {year month day} nextAiringEpisode {airingAt episode} coverImage {large} averageScore }
''';

  Future<List<JsonRow>> _cached(
    String key,
    Future<List<JsonRow>> Function() load,
  ) async {
    Future<List<JsonRow>> read(Duration ttl) async {
      try {
        return _rows((await cache.get(key, ttl: ttl))?['rows']);
      } catch (_) {
        return [];
      }
    }

    final hit = await read(const Duration(minutes: 25));
    if (hit.isNotEmpty) return hit;
    try {
      final result = await load().timeout(const Duration(seconds: 15));
      if (result.isNotEmpty) {
        try {
          await cache.put(key, {'rows': result});
        } catch (_) {}
        return result;
      }
    } catch (_) {}
    return read(const Duration(hours: 6));
  }

  Future<List<JsonRow>> _bangumi() async {
    final data = await client.getBytes(
      'https://api.bgm.tv/calendar',
      headers: {
        'User-Agent':
            'xiangfengzhinai666-anime-client/${AppInfo.version} (${AppInfo.repository})',
      },
    );
    return [
      for (final day in _rows(jsonDecode(utf8.decode(data))))
        for (final item in _rows(day['items']))
          if (item['type'] == 2)
            {
              for (final k in [
                'id',
                'name',
                'name_cn',
                'air_date',
                'air_weekday',
              ])
                k: item[k],
            },
    ];
  }

  Future<List<JsonRow>> _page(int page, DateTime today) async {
    final data = await client.postJson(
      AniListCatalog.endpoint,
      body: jsonEncode({
        'query': query,
        'variables': {
          'page': page,
          'after': _stamp(today.subtract(const Duration(days: 120))),
          'before': _stamp(today.add(const Duration(days: 91))),
        },
      }),
      headers: {'Content-Type': 'application/json'},
      tag: 'airing-index',
    );
    final result = data['data'];
    if (result is! Map) return [];
    return [
      for (final k in ['active', 'ended', 'upcoming'])
        if (result[k] is Map) ..._rows(result[k]['media']),
    ];
  }

  Future<List<AnimeSummary>> load(
    Future<List<AnimeSummary>> primary,
    ShowLinks links,
  ) async {
    final now = DateTime.now().toUtc();
    final today = beijing(now);
    final catalogs = Future.wait([
      _cached('calendar.bgm.v1', _bangumi),
      for (int page = 1; page <= 4; page++)
        _cached('calendar.ani.v1.$page', () => _page(page, today)),
    ]);
    // 目录请求互相独立，播放站失败或长时间无响应时仍展示资料。
    List<AnimeSummary> items;
    try {
      items = await primary.timeout(const Duration(seconds: 12));
    } catch (_) {
      items = const [];
    }
    final result = await catalogs;
    return reconcile(
      items,
      result.first,
      result.skip(1).expand((p) => p).toList(),
      now,
      links: links,
    );
  }

  static List<AnimeSummary> reconcile(
    List<AnimeSummary> items,
    List<JsonRow> bgm,
    List<JsonRow> ani,
    DateTime now, {
    ShowLinks links = const ShowLinks(),
  }) {
    final today = beijing(now);
    final date = DateTime.utc(today.year, today.month, today.day);
    final byId = {
      for (final row in ani)
        if (row['id'] is int) '${row['id']}': row,
    };
    final aliases = {for (final row in byId.values) row: _aliases(row)};
    final result = <AnimeSummary>[];
    final used = <int>{};
    final calendar = <String, List<JsonRow>>{};
    for (final b in bgm) {
      for (final key in _names(b, ['name_cn', 'name'])) {
        calendar.putIfAbsent(key, () => []).add(b);
      }
    }

    for (final item in items) {
      final manual = links.fromPlay(item.id, CatalogSource.anilist);
      final matches =
          calendar[_key(item.title)]?.where((b) {
            final start = DateTime.tryParse('${b["air_date"]}');
            return item.year == null ||
                start == null ||
                item.year == start.year;
          }).toList() ??
          [];
      final bg = matches.length == 1 ? matches.single : null;
      final candidates = manual == null
          ? byId.values
                .where(
                  (a) =>
                      links.fromCatalog('anilist:${a['id']}') == null &&
                      _same(item, bg, a, aliases[a]!),
                )
                .toList()
          : [
              if (byId[manual.catalog.sourceId] != null)
                byId[manual.catalog.sourceId]!,
            ];
      final record =
          candidates.length == 1 && !used.contains(candidates.single['id'])
          ? candidates.single
          : null;
      if (record != null) used.add(record['id']);
      final info = _resolve(
        item,
        bg,
        record,
        now,
        date,
        manual != null || candidates.isNotEmpty || matches.length > 1,
      );
      final day = info.next != null
          ? beijing(info.next!).weekday
          : bg?['air_weekday'] as int?;
      result.add(
        item.withAiring(
          info,
          day: day != null && day >= 1 && day <= 7 ? day : null,
        ),
      );
    }

    // 独立资料条目保留 AniList ID。只有已确认的手动关联才可跨站跟踪分集。
    final localized = <String, String>{};
    final ambiguous = <String>{};
    for (final pair in originalTitles.entries) {
      final native = _key(pair.value);
      if (localized.containsKey(native)) ambiguous.add(native);
      localized[native] = pair.key;
    }
    for (final entry in byId.values) {
      if (used.contains(entry['id'])) continue;
      final status = entry['status'];
      final start = _date(entry['startDate']);
      if (status == 'NOT_YET_RELEASED') {
        if (start == null ||
            start.isBefore(date) ||
            start.difference(date).inDays > 90) {
          continue;
        }
      } else if (status == 'FINISHED') {
        final end = _date(entry['endDate']);
        if (end == null ||
            end.isAfter(date) ||
            date.difference(end).inDays >= 14) {
          continue;
        }
      } else if (status != 'RELEASING' && status != 'HIATUS') {
        continue;
      }
      if (entry['title'] is! JsonRow) continue;
      final summary = AniListCatalog.parseSummary(entry);
      if (summary == null) continue;
      final native = _key('${entry['title']['native'] ?? ''}');
      final matches = calendar[native]?.where((b) {
        final date = DateTime.tryParse('${b["air_date"]}');
        return start != null &&
            date != null &&
            start.difference(date).inDays.abs() <= 3 &&
            _key('${b["name"] ?? ""}') == native;
      }).toList();
      final bg = matches?.length == 1 ? matches!.single : null;
      final info = _resolve(summary, bg, entry, now, date, false);
      final day = info.next != null
          ? beijing(info.next!).weekday
          : bg?['air_weekday'];
      final validDay = day is int && day >= 1 && day <= 7;
      if (info.state == AiringState.ongoing && !validDay) continue;
      // 无播出日且没有同名日历条目的长期更新短片不占用新番周表。
      if (info.state == AiringState.uncertain && bg == null) continue;
      final cn = '${bg?['name_cn'] ?? ''}'.trim();
      final original = '${entry['title']['native'] ?? ''}'.trim();
      final title = cn.isNotEmpty
          ? cn
          : ambiguous.contains(native)
          ? null
          : localized[native] ?? (original.isEmpty ? null : original);
      final binding = links.fromCatalog(summary.id);
      final item = binding?.play ?? summary;
      result.add(
        item.withAiring(
          info,
          day: validDay ? day : null,
          displayTitle: binding == null ? title : null,
        ),
      );
    }
    return result;
  }

  static Set<String> _names(JsonRow row, List<String> fields) => {
    for (final field in fields)
      if (row[field] is String && (row[field] as String).trim().isNotEmpty)
        _key(row[field]),
  }..remove('');

  static Set<String> _aliases(JsonRow entry) {
    final titles = entry['title'];
    if (titles is! JsonRow) return {};
    final aliases = _names(titles, ['native', 'english', 'romaji']);
    for (final synonym in entry['synonyms'] as List? ?? const []) {
      if (synonym is String && _key(synonym).length >= 3) {
        aliases.add(_key(synonym));
      }
    }
    return aliases;
  }

  static bool _same(
    AnimeSummary item,
    JsonRow? bg,
    JsonRow entry,
    Set<String> aliases,
  ) {
    final titles = entry['title'];
    if (titles is! JsonRow) return false;
    final start = _date(entry['startDate']);
    final bgStart = DateTime.tryParse('${bg?["air_date"]}');
    if (start != null &&
        item.year != null &&
        start.year != item.year &&
        (bgStart == null || start.difference(bgStart).inDays.abs() > 3)) {
      return false;
    }
    final key = _key(item.title);
    final nativeTitle = originalTitles[item.title];
    // 先行播出和电视首播可能相差一周。仅完整中日文对照且集数一致时放宽。
    final gap = bgStart != null && start != null
        ? bgStart.difference(start).inDays.abs()
        : null;
    if ((gap == null ||
            gap <= 3 ||
            (gap <= 7 &&
                item.totalEpisodes != null &&
                item.totalEpisodes == entry['episodes'])) &&
        nativeTitle != null &&
        item.year != null &&
        start?.year == item.year &&
        titles['native'] is String &&
        _key(nativeTitle) == _key(titles['native'])) {
      return true;
    }
    if (gap != null && gap > 3) {
      return false;
    }
    if (key.isNotEmpty &&
        aliases.contains(key) &&
        (item.year == null || start != null)) {
      return true;
    }
    if (bg == null || bgStart == null || start == null) {
      return false;
    }
    final jp = _key('${bg["name"] ?? ""}');
    if (jp.isEmpty) return false;
    if (aliases.contains(jp)) return true;
    // 同一首播日附近才允许年份后缀、主标题与副标题差异，拒绝续作、特别篇。
    final native = _key('${titles["native"] ?? ""}');
    if (native == '$jp${start.year}') return true;
    if (jp.length < 8 ||
        native.length < 8 ||
        (!jp.startsWith(native) && !native.startsWith(jp))) {
      return false;
    }
    final suffix = jp.length > native.length
        ? jp.substring(native.length)
        : native.substring(jp.length);
    if (RegExp(r'^(第|season|part|劇場|ova|sp|mini|ミニ|[0-9])').hasMatch(suffix)) {
      return false;
    }
    return entry['episodes'] == item.totalEpisodes &&
        (item.totalEpisodes ?? 0) > 0;
  }

  static AiringInfo _resolve(
    AnimeSummary show,
    JsonRow? bg,
    JsonRow? ani,
    DateTime now,
    DateTime date,
    bool blocked,
  ) {
    if (ani != null) {
      final start = _date(ani['startDate']);
      final end = _date(ani['endDate']);
      final ep = ani['nextAiringEpisode'];
      final stamp = ep is Map ? ep['airingAt'] : null;
      final next = stamp is int
          ? DateTime.fromMillisecondsSinceEpoch(stamp * 1000, isUtc: true)
          : null;
      final upcoming = next != null && next.isAfter(now);
      var state = switch (ani['status']) {
        'FINISHED' => AiringState.ended,
        'HIATUS' => AiringState.paused,
        'NOT_YET_RELEASED' => AiringState.upcoming,
        'RELEASING' => AiringState.ongoing,
        _ => AiringState.uncertain,
      };
      if (state == AiringState.ongoing) {
        if (start != null && start.isAfter(date)) {
          state = AiringState.upcoming;
        } else if (end != null && end.isBefore(date) && !upcoming) {
          state = AiringState.uncertain;
        } else if (upcoming && next.difference(now).inDays >= 14) {
          state = AiringState.paused;
        } else if (!upcoming && (bg == null || next != null)) {
          state = AiringState.uncertain;
        }
      }
      return AiringInfo(
        state,
        next: upcoming && state != AiringState.ended ? next : null,
        episode: upcoming && state != AiringState.ended
            ? ep['episode'] as int?
            : null,
        total: ani['episodes'] as int?,
        catalogId: ani['id'] as int?,
        ended: end,
        start: start,
        evidence: bg == null ? 'AniList' : 'Bangumi · AniList',
      );
    }
    // 缺少交叉验证时，只接受带明确集号、尚未收齐的站点排期。
    final n = show.siteEpisode;
    if (!blocked &&
        n != null &&
        n > 0 &&
        n < (show.totalEpisodes ?? 0) &&
        RegExp(r'周[一二三四五六日天]').hasMatch(show.status)) {
      return AiringInfo(
        AiringState.ongoing,
        evidence: bg == null ? '次元城排期' : 'Bangumi · 次元城',
      );
    }
    return const AiringInfo(AiringState.uncertain, evidence: '缺少可靠的放送记录');
  }
}
