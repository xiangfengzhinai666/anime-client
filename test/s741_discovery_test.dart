import 'dart:async';
import 'dart:io';

import 'package:anime_client/features/catalog/data/catalog_merge.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/watch_link.dart';
import 'package:anime_client/features/catalog/widgets/watch_platforms.dart';
import 'package:anime_client/features/catalog/widgets/paged_grid_view.dart';
import 'package:anime_client/features/play/data/media_libraries.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/data/catalog_sources.dart';
import 'package:anime_client/features/search/search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

AnimeSummary show(String title) =>
    AnimeSummary(source: CatalogSource.bili, sourceId: title, title: title);
CatalogPage page(String title) =>
    CatalogPage(items: [show(title)], page: 1, hasMore: false);

void main() {
  test('平台入口限制域名、路径、协议并丢弃跟踪参数', () {
    for (final invalid in [
      'javascript:alert(1)',
      'file:///C:/movie',
      'https://netflix.com.evil.org/title/1',
      'https://user@netflix.com/title/123',
      'https://www.youtube.com/redirect?v=123',
      'https://netflix.com:8080/title/2',
      'https://www.bilibili.com/bangumi/play/ep0',
    ]) {
      expect(WatchLink.parse(invalid), isNull, reason: invalid);
    }
    expect(
      WatchLink.parse('http://www.netflix.com/title/123?test=1')!.uri
          .toString(),
      'https://www.netflix.com/title/123',
    );
    expect(
      WatchLink.parse('https://www.youtube.com/playlist?list=abc&other=0')!
          .uri
          .query,
      'list=abc',
    );
  });

  test('AniList 仅收录播放链接，跳过未标号和小数集，缓存保留来源', () {
    final links = WatchLink.aniList({
      'externalLinks': [
        {'type': 'INFO', 'url': 'https://www.netflix.com/title/777'},
        {'type': 'STREAMING', 'url': 'https://www.bilibili.tv/en/media/123'},
      ],
      'streamingEpisodes': [
        for (final n in [
          'Episode 2 - A',
          'Episode 1.5 - SP',
          'PV',
          'Episode 2 - A',
        ])
          {'title': n, 'url': 'http://www.crunchyroll.com/watch/foo'},
      ],
    });
    final data = AnimeDetail(summary: show('星'), watchLinks: links);
    final cached = AnimeDetail.fromJson(data.toJson());
    expect(cached.watchLinks.map((e) => e.episode), [null, 2]);
    expect(cached.watchLinks.map((e) => e.site), [
      'Bilibili TV',
      'Crunchyroll',
    ]);
    expect(
      AnimeDetail.fromJson(data.toJson()..remove('watchLinks')).watchLinks,
      isEmpty,
    );
  });

  testWidgets('B站跳集、不同配音和预告不影响实际分集链接', (tester) async {
    useMobileSize(tester);
    final links = WatchLink.bili('123', [
      {'id': 5, 'title': 'PV'},
      {'id': 13, 'title': '3', 'cid': 999},
      {'id': 18, 'title': '3'},
      {'id': 11, 'title': '1'},
    ]);
    final detail = AnimeDetail(summary: show('123'), watchLinks: links);
    Uri? opened;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          openWatchLinkProvider.overrideWithValue((link) {
            opened = link.uri;
            return true;
          }),
        ],
        child: MaterialApp(
          home: Scaffold(body: WatchPlatforms(detail: detail)),
        ),
      ),
    );
    await tester.tap(find.text('B站'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 集'), findsNothing);
    await tester.tap(find.text('第 3 集'));
    await tester.pumpAndSettle();
    if (Platform.isWindows) {
      expect(opened, isNull);
      await tester.tap(find.byTooltip('在浏览器打开'));
      await tester.pumpAndSettle();
    }
    expect(opened.toString(), 'https://www.bilibili.com/bangumi/play/ep13');
    expect(tester.takeException(), isNull);
  });

  test('同年同集数也要区分续季及不同 Part', () {
    for (final title in ['星辰 第二季', '星辰 第2期', '星辰 Season 2', '星辰 Part 2']) {
      expect(
        CatalogMerger.isDuplicate(show('星辰'), show(title)),
        isFalse,
        reason: title,
      );
    }
  });

  test('按延迟排序不动禁用源，失败源置后，数值相同时保留手动顺序', () {
    const a = MediaLibrary.builtin;
    const b = MediaLibrary(LibraryKind.folder, 'B', '/b', enabled: false);
    const c = MediaLibrary(LibraryKind.folder, 'C', '/c');
    const d = MediaLibrary(LibraryKind.folder, 'D', '/d');
    expect(rankLibraries([a, b, c, d], {'B': 1, 'C': 4, 'D': 4}), [c, b, d, a]);
    expect(rankLibraries([a, b, c, d], {'次元城': 9, 'C': 5, 'D': 2}), [
      d,
      b,
      c,
      a,
    ]);
  });

  testWidgets('切换搜索来源后忽略旧请求的成功与异常', (tester) async {
    useDesktopSize(tester);
    final old = Completer<CatalogPage>();
    final slow = Completer<CatalogPage>();
    Widget make(String id, Future<CatalogPage> result) => ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PagedGridView(
              resetToken: id,
              fetch: (_) => result,
              onTap: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(make('first', old.future));
    await tester.pumpWidget(make('second', slow.future));
    await tester.pumpWidget(make('third', Future.value(page('新结果'))));
    await tester.pump();
    old.complete(page('旧结果'));
    slow.completeError(StateError('失败'));
    await tester.pumpAndSettle();
    expect(find.text('新结果'), findsOneWidget);
    expect(find.text('旧结果'), findsNothing);
    expect(find.text('加载失败，点击重试'), findsNothing);
  });

  testWidgets('单源搜索仅查询选中平台，切换平台保留关键词', (tester) async {
    useMobileSize(tester);
    final calls = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(FakeCatalogRepository()),
          catalogAdaptersProvider.overrideWithValue([
            for (final s in CatalogSource.values)
              CatalogSourceAdapter(
                source: s,
                search: (kw, {required page}) async {
                  calls.add('${s.key}-$kw');
                  return CatalogPage(
                    items: const [],
                    page: page,
                    hasMore: false,
                  );
                },
                detail: (_) async => throw UnimplementedError(),
              ),
          ]),
        ],
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.tap(find.text('B站'));
    await tester.enterText(find.byType(TextField), '星辰');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('AniList'));
    await tester.pumpAndSettle();
    expect(calls, ['bili-星辰', 'anilist-星辰']);
    expect(tester.takeException(), isNull);
  });
}
