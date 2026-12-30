import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/core/logging/app_logger.dart';
import 'package:anime_client/core/network/api_client.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/data/airing_calendar.dart';
import 'package:anime_client/features/catalog/data/airing_info.dart';
import 'package:anime_client/features/catalog/data/anilist_catalog.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/show_links.dart';
import 'package:anime_client/features/catalog/detail_page.dart';
import 'package:anime_client/features/library/weekly_page.dart';
import 'package:anime_client/features/library/weekly_updates.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

final now = DateTime.utc(2026, 12, 29, 16);
const site = AnimeSummary(
  source: CatalogSource.cycani,
  sourceId: '6',
  title: '星海',
  year: 2026,
  broadcastDay: 1,
);
const bg = {
  'name_cn': '星海',
  'name': '星の海',
  'air_date': '2026-10-02',
  'air_weekday': 2,
};
JsonRow show({
  int id = 8,
  String name = '星の海',
  String state = 'RELEASING',
  DateTime? next,
}) => {
  'id': id,
  'status': state,
  'title': {'native': name},
  'episodes': 12,
  'startDate': {'year': 2026, 'month': 10, 'day': 1},
  if (next != null)
    'nextAiringEpisode': {
      'episode': 9,
      'airingAt': next.millisecondsSinceEpoch ~/ 1000,
    },
};
final active = show(next: now.add(const Duration(hours: 1)));
final detail = AniListCatalog.parseDetail(active);
const links = ShowLinks([
  ShowLink(
    catalog: AnimeSummary(
      source: CatalogSource.anilist,
      sourceId: '8',
      title: '星の海',
    ),
    play: site,
    catalogEpisode: 1,
    playEpisode: 1,
  ),
]);

void main() {
  test('同星期按日期优先，今晚的节目排在下周清晨之前', () {
    final items = AiringCalendar.reconcile([], [], [
      show(id: 2, next: now.add(const Duration(days: 7, hours: 6))),
      show(id: 3, name: '夜风', next: now.add(const Duration(hours: 20))),
    ], now);
    expect(onDay(items, 3).map((s) => s.id), ['anilist:3', 'anilist:2']);
  });
  test('播放站空列表仍按北京时间和原始资料ID展示、去重，中文标题来自日历', () {
    final item = AiringCalendar.reconcile(
      [],
      [bg],
      [active, active],
      now,
    ).single;
    expect(item.id, 'anilist:8');
    expect(item.title, '星海');
    expect(item.broadcastDay, 3);
    expect(item.availability, '等待收录');
    expect(item.siteEpisode, isNull);
    expect(item.airing!.episode, 9);
    expect(detail.episodes, isEmpty);
    expect(detail.summary.totalEpisodes, 12);
    expect(CatchUp.calculate(detail, [], seen: 0), isNull);
  });
  test('AniList 独立可用，过期排期及无日期项目不进入连载', () {
    final result = AiringCalendar.reconcile([], [], [
      active,
      show(id: 2),
      show(id: 3, next: now),
      show(id: 4, state: 'HIATUS'),
      show(id: 5, state: 'CANCELLED'),
    ], now);
    expect(result.where((s) => s.scheduled).single.id, 'anilist:8');
    expect(
      result.singleWhere((s) => s.sourceId == '4').airing!.state,
      AiringState.paused,
    );
  });
  test('跨站同条目优先本站，保留资料ID，离线序列化仍能对应追番', () {
    final merged = AiringCalendar.reconcile([site], [bg], [active], now).single;
    expect(merged.id, 'cycani:6');
    expect(AnimeSummary.fromJson(merged.toJson()).airingCatalogId, 'anilist:8');
  });
  test('手动绑定优先且不让同名来源占用已绑定的排期', () {
    final items = AiringCalendar.reconcile(
      [site],
      [bg],
      [
        active,
        show(id: 9, name: '星海 第二季', next: now.add(const Duration(days: 1))),
      ],
      now,
      links: links,
    );
    expect(items.map((s) => s.id), ['cycani:6', 'anilist:9']);
    expect(
      AiringCalendar.reconcile([], [], [active], now, links: links).single.id,
      'cycani:6',
    );
  });
  test('次元城故障不阻断有资料缓存的排期，不依赖外部联网', () async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    final cache = CatalogCacheDao(db);
    await cache.put('calendar.bgm.v1', {
      'rows': [bg],
    });
    for (int n = 1; n <= 4; n++) {
      await cache.put('calendar.ani.v1.$n', {
        'rows': [
          show(next: DateTime.now().toUtc().add(const Duration(days: 1))),
        ],
      });
    }
    final calendar = AiringCalendar(ApiClient(logger: AppLogger()), cache);
    final items = await calendar.load(
      Future.error(Exception('播放站无法连接')),
      const ShowLinks(),
    );
    expect(items.single.id, 'anilist:8');
    expect(items.single.scheduled, isTrue);
  });
  testWidgets('资料页预计集数不能生成播放按钮或假分集，仍可追番', (tester) async {
    useDesktopSize(tester);
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          catalogRepositoryProvider.overrideWithValue(
            FakeCatalogRepository(detail: detail),
          ),
        ],
        child: const MaterialApp(
          home: AnimeDetailPage(internalId: 'anilist:8'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('从第 1 集开始'), findsNothing);
    expect(find.text('等待收录'), findsOneWidget);
    expect(find.text('手动匹配'), findsOneWidget);
    await tester.tap(find.byTooltip('追番'));
    await tester.pumpAndSettle();
    expect(find.text('想看'), findsOneWidget);
    await tester.tap(find.text('想看'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已加入'), findsOneWidget);
    await shutdownApp(tester);
  });
  testWidgets('先收藏资料，再收录时只看追番仍显示，未核实分集不提醒', (tester) async {
    useDesktopSize(tester);
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await tester.runAsync(() async {
      await FavoritesDao(db).upsert(
        bangumiId: 8,
        source: 'anilist',
        title: '星海',
        category: FavoriteCategory.want,
      );
    });
    final items = AiringCalendar.reconcile([site], [bg], [
      active,
      show(id: 9, name: '夜风', next: now.add(const Duration(hours: 2))),
    ], now);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          catalogRepositoryProvider.overrideWithValue(
            FakeCatalogRepository(items: items),
          ),
          weeklyProvider.overrideWith(
            (ref) async => (items: items, fetched: now, offline: false),
          ),
        ],
        child: const MaterialApp(home: WeeklyPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(beijing(DateTime.now()).weekday == 3 ? '今天' : '周三'),
    );
    await tester.pumpAndSettle();
    expect(find.text('星海'), findsOneWidget);
    expect(find.text('夜风'), findsOneWidget);
    await tester.tap(find.text('本站收录 1'));
    await tester.pumpAndSettle();
    expect(find.text('夜风'), findsNothing);
    await tester.tap(find.text('只看追番'));
    await tester.pumpAndSettle();
    expect(find.text('星海'), findsOneWidget);
    expect(find.text('待追 0'), findsOneWidget);
    expect(find.textContaining('全部已读'), findsNothing);
    await shutdownApp(tester);
  });
}
