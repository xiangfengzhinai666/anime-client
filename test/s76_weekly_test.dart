import 'dart:async';

import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/core/storage/app_database.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/cycani_catalog.dart';
import 'package:anime_client/features/catalog/data/show_links.dart';
import 'package:anime_client/features/library/weekly_page.dart';
import 'package:anime_client/features/library/weekly_updates.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

const show = AnimeSummary(
  source: CatalogSource.cycani,
  sourceId: '9',
  title: '夜航',
  broadcastDay: 2,
  totalEpisodes: 48,
  status: '周二 20:30 更新',
);
const second = AnimeSummary(
  source: CatalogSource.cycani,
  sourceId: '8',
  title: '无时刻',
  broadcastDay: 2,
);
const other = AnimeSummary(
  source: CatalogSource.bili,
  sourceId: '9',
  title: '夜航 第二季',
  totalEpisodes: 3,
);
const link = ShowLink(
  catalog: other,
  play: show,
  catalogEpisode: 1,
  playEpisode: 13,
);

AnimeDetail detail(List<int> numbers) => AnimeDetail(
  summary: show,
  episodes: [
    for (final n in numbers)
      AnimeEpisode(index: n, title: '第$n集', sectionId: '$n'),
    const AnimeEpisode(index: 999, title: '预告'),
  ],
);

HistoryEntry watched(
  int n, {
  String source = 'cycani',
  int position = 90,
  int duration = 100,
}) => HistoryEntry(
  bangumiId: 9,
  episode: n,
  title: '',
  episodeTitle: '',
  cover: '',
  positionSeconds: position,
  durationSeconds: duration,
  source: source,
  updatedAt: DateTime.utc(2026, 1, n),
);

class _Repo extends FakeCatalogRepository {
  bool offline = false;
  int loads = 0;
  int details = 0;
  List<int> episodes = [13, 15];
  @override
  Future<CatalogPage> seasonNow({int limit = 12}) async {
    loads++;
    if (offline) throw Exception('模拟网络中断');
    final items = [
      show,
      second,
      for (int i = 100; i < 115; i++)
        AnimeSummary(
          source: CatalogSource.cycani,
          sourceId: '$i',
          title: '排期$i',
          broadcastDay: 4,
        ),
    ];
    return CatalogPage(
      items: items.take(limit).toList(),
      page: 1,
      hasMore: false,
    );
  }

  @override
  Future<AnimeDetail> detail(String id, {bool force = false}) async {
    details++;
    return AnimeDetail(
      summary: show,
      episodes: [
        for (final n in episodes)
          AnimeEpisode(index: n, title: '第$n集', sectionId: '$n'),
      ],
    );
  }
}

void main() {
  test('真实周表字段保留星期，按站点 ID 去重，缺少时间仍显示', () {
    final data = CycaniCatalog.parseWeek([
      {
        'weekday': '2',
        'videos': [
          {'video_id': 8, 'title': '夜航', 'remarks': ''},
          {'video_id': 9, 'title': '夜航', 'remarks': '08|周二9:05后'},
          {'video_id': 10, 'title': '傍晚', 'remarks': '12|周二18:45后'},
        ],
      },
      {
        'weekday': 3,
        'videos': [
          {'video_id': 9, 'title': '重复'},
        ],
      },
      {
        'weekday': 8,
        'videos': [
          {'video_id': 20, 'title': '错误日期'},
        ],
      },
      {'weekday': 7, 'videos': null},
    ]);
    expect(data, hasLength(3));
    final sorted = onDay(data, 2);
    expect(sorted.map((e) => e.sourceId), ['9', '10', '8']);
    expect(airTime(sorted.first), '09:05');
    expect(airTime(sorted.last), isNull);
    expect(AnimeSummary.fromJson(sorted.first.toJson()).broadcastDay, 2);
    expect(onDay(data, 3), isEmpty);
  });
  test('跨年和跨日按北京时间选择今天', () {
    expect(shanghaiTime(DateTime.utc(2026, 12, 31, 15, 59)).day, 31);
    expect(shanghaiTime(DateTime.utc(2026, 12, 31, 16)).year, 2027);
  });
  test('总集数、缺集和不可播放的预告都不增加待看数', () {
    final result = CatchUp.calculate(detail([1, 2, 4, 4]), [
      watched(1),
      watched(2, source: 'bili'),
    ], seen: 0)!;
    expect(result.released, [1, 2, 4]);
    expect(result.pending, [2, 4]);
    expect(result.next, 2);
    expect(result.unread, isTrue);
    expect(CatchUp.calculate(detail([]), [], seen: 0), isNull);
  });
  test('最新半集优先续播，90% 算完播，未知时长不会误判已看', () {
    final result = CatchUp.calculate(detail([1, 2, 3, 4]), [
      watched(2, position: 89),
      watched(3, duration: 0),
      watched(4),
    ], seen: 0)!;
    expect(result.pending, [1, 2, 3]);
    expect(result.next, 3);
    expect(result.unread, isFalse);
    final done = CatchUp.calculate(detail([1]), [watched(1)], seen: 0)!;
    expect(done.next, isNull);
    expect(done.pending, isEmpty);
  });
  test('确认过的季号映射排除前后季，播放仍用真实集号', () {
    final result = CatchUp.calculate(
      detail([1, 12, 13, 15, 16]),
      [watched(13)],
      seen: 15,
      link: link,
    )!;
    expect(result.released, [13, 15]);
    expect(result.next, 15);
    expect(result.unread, isFalse);
  });
  test('首页和周表共享请求，断网用缓存且保留分组信息', () async {
    final db = newMemoryDatabase();
    final repo = _Repo();
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        catalogRepositoryProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(() async {
      scope.dispose();
      await db.close();
    });
    expect((await scope.read(homeSeasonProvider.future)).items, hasLength(12));
    expect((await scope.read(weeklyProvider.future)).items, hasLength(17));
    expect(repo.loads, 1);
    repo.offline = true;
    final cached = await scope.refresh(weeklyProvider.future);
    expect(cached.offline, isTrue);
    expect(cached.items.first.broadcastDay, 2);
    expect(repo.loads, 2);
    expect(repo.details, 0);
  });
  test('已读持久化，旧记录不能回退；出现新集才再次提醒，追平后自动消除', () async {
    final db = newMemoryDatabase();
    final repo = _Repo();
    final dao = SettingsDao(db);
    await FavoritesDao(db).upsert(
      bangumiId: 9,
      title: '夜航',
      source: 'bili',
      category: FavoriteCategory.watching,
    );
    await FavoritesDao(db)
        .upsert(bangumiId: 8, title: '想看', category: FavoriteCategory.want);
    await ShowLinkStore(dao).save(link);
    ProviderContainer open() => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        catalogRepositoryProvider.overrideWithValue(repo),
      ],
    );
    var scope = open();
    addTearDown(() async {
      scope.dispose();
      await db.close();
    });
    Future<void> until(bool Function(UpdateList) check) async {
      final ok = Completer<void>();
      final sub = scope.listen(updatesProvider, (_, next) {
        if (!ok.isCompleted && check(next)) ok.complete();
      }, fireImmediately: true);
      await ok.future.timeout(const Duration(seconds: 4));
      sub.close();
    }

    scope.listen(updatesProvider, (_, _) {});
    await until((u) => u.shows[show.id]?.unread == true);
    expect(repo.details, 1);
    await markRead(dao, show.id, 15);
    await markRead(dao, show.id, 13);
    scope.dispose();
    scope = open();
    scope.listen(updatesProvider, (_, _) {});
    await until((u) => u.shows[show.id]?.unread == false);
    expect(scope.read(unreadCountProvider), 0);
    await ShowLinkStore(dao).remove(link);
    await until((u) => u.shows.isEmpty);
    await FavoritesDao(db)
        .upsert(bangumiId: 9, title: '夜航', category: FavoriteCategory.watching);
    repo.episodes = [13, 15, 16];
    await scope.refresh(weeklyProvider.future);
    await until((u) => u.shows[show.id]?.unread == true);
    for (final n in [13, 15, 16]) {
      await HistoryDao(db).saveProgress(
        bangumiId: 9,
        episode: n,
        positionSeconds: 95,
        durationSeconds: 100,
      );
    }
    await until((u) => u.shows[show.id]?.pending.isEmpty == true);
    expect(scope.read(unreadCountProvider), 0);
  });
  test('同一集刷新不重复查询；取消在看不会再拉取详情', () async {
    final db = newMemoryDatabase();
    final repo = _Repo();
    final dao = FavoritesDao(db);
    await dao.upsert(
      bangumiId: 9,
      title: '夜航',
      category: FavoriteCategory.watching,
    );
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        catalogRepositoryProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(() async {
      scope.dispose();
      await db.close();
    });
    final changes = StreamController<UpdateList>.broadcast();
    addTearDown(changes.close);
    scope.listen(updatesProvider, (_, v) => changes.add(v));
    await changes.stream
        .firstWhere((u) => u.shows.containsKey(show.id))
        .timeout(const Duration(seconds: 4));
    expect(repo.details, 1);
    final next = changes.stream.firstWhere((u) => u.shows.containsKey(show.id));
    await scope.refresh(weeklyProvider.future);
    await next.timeout(const Duration(seconds: 4));
    await scope.pump();
    expect(repo.details, 2);
    final emptied = changes.stream.firstWhere((u) => u.shows.isEmpty);
    await dao.editGroup({show.id}, FavoriteCategory.watched);
    await emptied.timeout(const Duration(seconds: 4));
    await scope.refresh(weeklyProvider.future);
    await scope.pump();
    expect(repo.details, 2);
  });

  testWidgets('首页与追番可以进入同一周表并返回原入口', (tester) async {
    useDesktopSize(tester);
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await bootApp(tester, db, repository: _Repo());
    for (final name in ['首页', '追番']) {
      if (name == '追番') {
        await tester.tap(find.text('追番').first);
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
      }
      await tester.tap(find.text('新番周表').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('全部 17'), findsOneWidget);
      await tester.tap(find.byType(BackButton).last);
      await tester.pumpAndSettle();
      expect(find.text('全部 17'), findsNothing);
      expect(find.text(name), findsWidgets);
    }
    await shutdownApp(tester);
  });

  for (final width in [390, 1280]) {
    testWidgets('周表 $width 像素下切换星期、筛选和清除提醒', (tester) async {
      tester.view.physicalSize = Size(width.toDouble(), 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = newMemoryDatabase();
      addTearDown(db.close);
      await tester.runAsync(() async {
        await FavoritesDao(db).upsert(
          bangumiId: 9,
          title: '夜航',
          category: FavoriteCategory.watching,
        );
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(_Repo()),
          ],
          child: const MaterialApp(home: WeeklyPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(shanghaiTime(DateTime.now()).weekday == 2 ? '今天' : '周二'),
      );
      await tester.pumpAndSettle();
      expect(find.text('无时刻'), findsOneWidget);
      await tester.tap(find.text('只看追番'));
      await tester.pumpAndSettle();
      expect(find.text('无时刻'), findsNothing);
      expect(find.text('夜航'), findsOneWidget);
      await tester.tap(find.text('待追 1'));
      await tester.pumpAndSettle();
      expect(find.text('接着看第 13 集'), findsOneWidget);
      await tester.tap(find.byTooltip('标为已读'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('标为已读'), findsNothing);
      expect(find.text('待追 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await shutdownApp(tester);
    });
  }
}
