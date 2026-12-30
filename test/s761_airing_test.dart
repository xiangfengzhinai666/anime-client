import 'package:anime_client/core/storage/app_database.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/catalog/data/airing_calendar.dart';
import 'package:anime_client/features/catalog/data/airing_info.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/show_links.dart';
import 'package:anime_client/features/library/weekly_updates.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime.utc(2026, 12, 29, 16);
const show = AnimeSummary(
  source: CatalogSource.cycani,
  sourceId: '3',
  title: '夜空',
  year: 2026,
  totalEpisodes: 12,
  siteEpisode: 9,
  status: '周二 20:00 更新',
  broadcastDay: 2,
);
const bg = {
  'name_cn': '夜空',
  'name': '夜の空',
  'air_date': '2026-10-01',
  'air_weekday': 2,
};
JsonRow date(int year, int month, int day) => {
  'year': year,
  'month': month,
  'day': day,
};
JsonRow media(
  String status, {
  int id = 8,
  String name = '夜空',
  int year = 2026,
  DateTime? next,
}) => {
  'id': id,
  'title': {'native': name},
  'status': status,
  'episodes': 12,
  'startDate': date(year, 10, 1),
  if (status == 'FINISHED') 'endDate': date(2026, 12, 29),
  if (next != null)
    'nextAiringEpisode': {
      'airingAt': next.millisecondsSinceEpoch ~/ 1000,
      'episode': 10,
    },
};
AnimeSummary resolve(
  List<JsonRow> rows, {
  List<JsonRow> calendar = const [],
  ShowLinks links = const ShowLinks(),
}) => AiringCalendar.reconcile([show], calendar, rows, now, links: links).first;

void main() {
  test('完结优先于未收齐的资源站排期，播出与本站进度分别保存', () {
    final s = resolve([media('FINISHED', name: '夜の空')], calendar: [bg]);
    expect(onDay([s], 2), isEmpty);
    expect(s.airing!.state, AiringState.ended);
    expect(s.siteEpisode, 9);
    expect(AnimeSummary.fromJson(s.toJson()).airing!.recent(now), isTrue);
  });
  test('近期完结含北京时间当天和前十三天', () {
    for (final day in [16, 17, 30, 31]) {
      expect(
        AiringInfo(
          AiringState.ended,
          ended: DateTime.utc(2026, 12, day),
        ).recent(now),
        day == 17 || day == 30,
      );
    }
  });
  test('下次放送转北京时间，跨日重排，首页排除下周同日', () {
    final s = resolve([
      media('RELEASING', next: now.add(const Duration(minutes: 30))),
    ]);
    expect(s.broadcastDay, 3);
    expect(airTime(s), '00:30');
    expect(airingToday([s], now), [s]);
    expect(airingToday([s], now.subtract(const Duration(days: 7))), isEmpty);
  });
  test('没有足够证据的同名续作不会占用原作排期', () {
    expect(
      resolve([
        media('FINISHED', year: 2025),
        media('FINISHED', name: '夜空 第二季'),
      ]).airing!.evidence,
      '次元城排期',
    );
    expect(
      resolve([media('FINISHED'), media('RELEASING', id: 9)]).airing!.state,
      AiringState.uncertain,
    );
  });
  test('手动匹配优先，目标没返回时不替换成同名条目', () {
    const pin = ShowLinks([
      ShowLink(
        catalog: AnimeSummary(
          source: CatalogSource.anilist,
          sourceId: '12',
          title: '另一个名字',
        ),
        play: show,
        catalogEpisode: 1,
        playEpisode: 1,
      ),
    ]);
    expect(
      resolve([
        media('FINISHED'),
        media('HIATUS', id: 12),
      ], links: pin).airing!.state,
      AiringState.paused,
    );
    expect(
      resolve([media('FINISHED')], links: pin).airing!.state,
      AiringState.uncertain,
    );
  });
  test('停播、过期和间隔过长的排期不进入连载', () {
    expect(resolve([media('HIATUS')]).scheduled, isFalse);
    expect(resolve([media('RELEASING', next: now)]).scheduled, isFalse);
    expect(
      resolve([media('RELEASING', next: now.add(const Duration(days: 15)))])
          .airing!
          .state,
      AiringState.paused,
    );
  });
  test('只知道总集数和星期不能判定连载，明确的未收齐排期才可回退', () {
    expect(resolve([]).scheduled, isTrue);
    for (final n in [null, 12]) {
      final item = AnimeSummary.fromJson({...show.toJson(), 'siteEpisode': n});
      expect(
        AiringCalendar.reconcile([item], [bg], [], now).single.scheduled,
        isFalse,
      );
    }
  });
  test('预告条目限未来90天，按原始资料ID去重且没有播放站ID', () {
    final first = {
      ...media('NOT_YET_RELEASED', name: '春天'),
      'startDate': date(2027, 1, 5),
    };
    final items = AiringCalendar.reconcile(
      [show],
      [],
      [
        first,
        first,
        {...first, 'id': 11, 'startDate': date(2027, 5, 1)},
      ],
      now,
    );
    expect(items.length, 2);
    expect(items.last.id, 'anilist:8');
    expect(items.last.scheduled, isFalse);
  });
  test('离开周表和早已完结的在看作品保留待追，旧分集不报新', () {
    final old = trackingItems([], {
      'cycani:3': FavoriteEntry(
        bangumiId: 3,
        title: '夜空',
        source: 'cycani',
        category: FavoriteCategory.watching.key,
        totalEpisodes: 12,
        cover: '',
        updatedAt: now,
      ),
    }).single;
    const progress = CatchUp([1, 2], [2], 2, true);
    final ended = resolve([media('FINISHED')]);
    expect(progress.forShow(ended, now).unread, isTrue);
    for (final item in [old, ended]) {
      final archive = progress.forShow(item, now.add(const Duration(days: 30)));
      expect(archive.next, 2);
      expect(archive.pending, [2]);
      expect(archive.unread, isFalse);
    }
  });
  test('Bangumi 缺失时片名对照仍需匹配年份和实时状态', () {
    const item = AnimeSummary(
      source: CatalogSource.cycani,
      sourceId: '4',
      title: '奇招百出的维多利亚',
      year: 2026,
    );
    AiringState state(String status, int year) => AiringCalendar.reconcile(
      [item],
      [],
      [media(status, name: '手札が多めのビクトリア', year: year)],
      now,
    ).singleWhere((s) => s.id == item.id).airing!.state;
    expect(state('FINISHED', 2026), AiringState.ended);
    expect(state('HIATUS', 2026), AiringState.paused);
    expect(state('FINISHED', 2025), AiringState.uncertain);
  });
}
