import 'dart:async';
import 'dart:io';

import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/core/storage/app_database.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/catalog_sources.dart';
import 'package:anime_client/features/catalog/data/show_links.dart';
import 'package:anime_client/features/catalog/widgets/show_link_card.dart';
import 'package:anime_client/features/danmaku/data/danmaku_models.dart';
import 'package:anime_client/features/play/data/play_models.dart';
import 'package:anime_client/features/play/data/play_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';

import 'test_helpers.dart';

const bili = AnimeSummary(
  source: CatalogSource.bili,
  sourceId: '88',
  title: '青空 第二季',
  year: 2024,
  totalEpisodes: 12,
);
const other = AnimeSummary(
  source: CatalogSource.bili,
  sourceId: '89',
  title: '青空 第二季',
  year: 2024,
  totalEpisodes: 12,
);
const ani = AnimeSummary(
  source: CatalogSource.anilist,
  sourceId: '88',
  title: 'Blue Sky',
);
const cyc = AnimeSummary(
  source: CatalogSource.cycani,
  sourceId: '88',
  title: '青空 第二季',
  year: 2024,
  totalEpisodes: 12,
);
const link = ShowLink(
  catalog: bili,
  play: cyc,
  catalogEpisode: 1,
  playEpisode: 13,
);
const reference = AnimeDetail(
  summary: bili,
  episodes: [
    AnimeEpisode(index: 1, title: '新篇', cid: 501),
    AnimeEpisode(index: 2, title: '出发', cid: 502),
    AnimeEpisode(index: 3, title: '远行', cid: 503),
  ],
);
const playable = AnimeDetail(
  summary: cyc,
  episodes: [
    AnimeEpisode(index: 13, title: '第13集', sectionId: '9013'),
    AnimeEpisode(index: 15, title: '第15集', sectionId: '9015'),
  ],
);

class _Repo extends FakeCatalogRepository {
  @override
  Future<AnimeDetail> detail(String id, {bool force = false}) async =>
      id == cyc.id
      ? playable
      : id == other.id
      ? const AnimeDetail(
          summary: other,
          episodes: [AnimeEpisode(index: 1, title: '改绑', cid: 999)],
        )
      : reference;
}

CatalogSourceAdapter catalog({VoidCallback? onSearch}) => CatalogSourceAdapter(
  source: CatalogSource.cycani,
  search: (q, {required page}) async {
    onSearch?.call();
    return const CatalogPage(items: [cyc, cyc], page: 1, hasMore: false);
  },
  detail: (_) async => playable,
);

PlaySourceAdapter adapter({VoidCallback? onSearch}) => PlaySourceAdapter(
  catalog: catalog(onSearch: onSearch),
  canPlay: (ep) => ep.sectionId.isNotEmpty,
  lines: (ep) async => [PlayLine(name: '测试', url: 'local:${ep.sectionId}')],
  danmaku: const {DanmakuSource.server},
);

void main() {
  test('本地库关闭再打开后保留来源、季号和双向集号', () async {
    configureTestSqlite();
    final temp = await Directory.systemTemp.createTemp('s7-match-');
    final file = File('${temp.path}/test.sqlite');
    final db = AppDatabase(NativeDatabase(file));
    await ShowLinkStore(SettingsDao(db)).save(link);
    await db.close();
    final next = AppDatabase(NativeDatabase(file));
    final store = ShowLinkStore(SettingsDao(next));
    final links = await store.read();
    expect(links.fromCatalog(bili.id)!.toPlay(3), 15);
    expect(links.fromPlay(cyc.id, CatalogSource.bili)!.toCatalog(13), 1);
    expect(links.fromCatalog(ani.id), isNull);
    await store.remove(link);
    expect((await store.read()).items, isEmpty);
    await next.close();
    await temp.delete(recursive: true);
  });

  test('同时绑定两个资料源，重新选择只替换同来源关联', () async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    final store = ShowLinkStore(SettingsDao(db));
    await Future.wait([
      store.save(link),
      store.save(
        const ShowLink(
          catalog: ani,
          play: cyc,
          catalogEpisode: 1,
          playEpisode: 1,
        ),
      ),
    ]);
    expect((await store.read()).members(ani.id), {ani.id, bili.id, cyc.id});
    await store.save(
      const ShowLink(
        catalog: other,
        play: cyc,
        catalogEpisode: 2,
        playEpisode: 13,
      ),
    );
    final next = await store.read();
    expect(next.members(cyc.id), {ani.id, other.id, cyc.id});
    expect(next.canonical(bili.id), bili.id);
    await expectLater(store.remove(link), throwsStateError);
    expect((await store.read()).items, hasLength(2));
  });

  test('无效匹配不能覆盖之前的有效关联', () async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    final store = ShowLinkStore(SettingsDao(db));
    await store.save(link);
    await expectLater(
      store.save(
        const ShowLink(
          catalog: bili,
          play: cyc,
          catalogEpisode: 0,
          playEpisode: 1,
        ),
      ),
      throwsFormatException,
    );
    expect((await store.read()).fromCatalog(bili.id)!.shift, 12);
  });

  test('手动映射优先，缺集不回退，不触发搜索', () async {
    var calls = 0;
    final resolver = PlaybackSources([adapter(onSearch: () => calls++)]);
    Future<EpisodeAddress?> resolve(int episode) => resolver.resolve(
      detail: reference,
      episode: episode,
      links: const ShowLinks([link]),
      lookup: (_) => Future.value(playable),
    );
    expect(await resolve(1), (id: cyc.id, episode: 13));
    expect(await resolve(2), isNull);
    expect(await resolve(3), (id: cyc.id, episode: 15));
    expect(calls, 0);
  });

  test('自动找源会核验真实分集，不能抢占手动匹配的另一部番', () async {
    final resolver = PlaybackSources([adapter()]);
    Future<EpisodeAddress?> resolve(ShowLinks links, int index) =>
        resolver.resolve(
          detail: reference,
          episode: index,
          links: links,
          lookup: (_) => Future.value(playable),
        );
    expect(await resolve(const ShowLinks(), 13), (id: cyc.id, episode: 13));
    expect(await resolve(const ShowLinks(), 14), isNull);
    expect(
      await resolve(
        const ShowLinks([
          ShowLink(
            catalog: other,
            play: cyc,
            catalogEpisode: 1,
            playEpisode: 13,
          ),
        ]),
        13,
      ),
      isNull,
    );
    expect(() => PlaybackSources([adapter(), adapter()]), throwsArgumentError);
  });

  test('卡片和弹幕按手动映射取 CID，不借用其他分集；改绑后刷新', () async {
    final db = newMemoryDatabase();
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        catalogRepositoryProvider.overrideWithValue(_Repo()),
      ],
    );
    addTearDown(() async {
      scope.dispose();
      await db.close();
    });
    final store = scope.read(showLinkStoreProvider);
    await store.save(link);
    final provider = episodeMetaProvider(cyc.id);
    final sub = scope.listen(provider, (_, next) {});
    final episodes = await scope.read(provider.future);
    expect(episodes.keys, [13, 15]);
    expect(episodes[13]!.cid, 501);
    expect(episodes[15]!.cid, 503);
    final changed = store.watch().firstWhere(
      (v) => v.fromCatalog(other.id) != null,
    );
    await store.save(
      const ShowLink(
        catalog: other,
        play: cyc,
        catalogEpisode: 1,
        playEpisode: 13,
      ),
    );
    await changed.timeout(const Duration(seconds: 2));
    await scope.pump();
    expect((await scope.read(provider.future))[13]!.cid, 999);
    sub.close();
  });

  test('统一追番状态，解绑后保留原有独立记录', () async {
    final db = newMemoryDatabase();
    final scope = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      scope.dispose();
      await db.close();
    });
    final store = scope.read(showLinkStoreProvider);
    final dao = scope.read(favoritesDaoProvider);
    await dao.upsert(
      bangumiId: 88,
      title: '甲',
      source: 'bili',
      category: FavoriteCategory.want,
    );
    await dao.upsert(
      bangumiId: 88,
      title: '乙',
      source: 'cycani',
      category: FavoriteCategory.want,
    );
    await store.save(link);
    await scope.read(showLinksProvider.future);
    final loaded = scope.read(favoritesProvider);
    if (loaded.isLoading) {
      final wait = Completer<void>();
      final sub = scope.listen(favoritesProvider, (_, next) {
        if (next.hasValue && !wait.isCompleted) wait.complete();
      });
      await wait.future.timeout(const Duration(seconds: 2));
      sub.close();
    }
    expect(scope.read(favoritesProvider).requireValue, hasLength(1));
    final aliases = scope.read(currentLinksProvider).members(cyc.id);
    await dao.editGroup(aliases, FavoriteCategory.watching);
    expect((await dao.find(88, source: 'bili'))!.category, 'watching');
    await store.remove(link);
    expect(await dao.count(), 2);
    expect((await store.read()).members(cyc.id), {cyc.id});
  });

  testWidgets('用户可以搜索、选择、保存集号并恢复自动匹配', (tester) async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    useDesktopSize(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          catalogRepositoryProvider.overrideWithValue(_Repo()),
          catalogAdaptersProvider.overrideWithValue([catalog()]),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ShowLinkCard(detail: reference, target: CatalogSource.cycani),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('手动匹配'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    await tester.tap(find.byType(ListTile));
    await tester.pumpAndSettle();
    expect(find.text('对齐分集'), findsOneWidget);
    expect(find.textContaining('当前可对应 2 集'), findsOneWidget);
    await tester.tap(find.text('保存匹配'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 13 集'), findsOneWidget);
    expect(find.text('更改匹配'), findsOneWidget);
    await tester.tap(find.text('恢复自动'));
    await tester.pumpAndSettle();
    expect(find.text('手动匹配'), findsOneWidget);
    await shutdownApp(tester);
  });
}
