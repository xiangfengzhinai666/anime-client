import 'dart:io';

import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/guest_catalog.dart';
import 'package:anime_client/features/catalog/data/watch_link.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/widgets/guest_results.dart';
import 'package:anime_client/features/catalog/widgets/watch_platforms.dart';
import 'package:anime_client/features/search/search_page.dart';
import 'package:anime_client/features/settings/media_sources_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  final catalog = GuestCatalog.parse(
    File('assets/guest.json').readAsStringSync(),
  );

  test('游客片单支持简繁、日文和别名，所有链接符合平台白名单', () {
    expect(catalog.shows.length, greaterThan(500));
    expect(catalog.shows.map((s) => s.id).toSet().length, catalog.shows.length);
    for (final show in catalog.shows) {
      expect(show.options, isNotEmpty);
      for (final option in show.options) {
        expect(
          WatchLink.parse(option.link.uri.toString())?.uri,
          option.link.uri,
        );
      }
    }
    for (final query in ['碧蓝档案', '蔚藍檔案', 'Blue Archive', 'ブルーアーカイブ']) {
      expect(
        catalog.search(query).any((s) => s.id == 'anilist:160589'),
        isTrue,
      );
    }
    expect(catalog.search('。。'), isEmpty);
  });
  test('仅按资料绑定或同年唯一的完整标题匹配，禁止猜测续季', () {
    const summary = AnimeSummary(
      source: CatalogSource.cycani,
      sourceId: '9',
      title: '葬送的芙莉莲',
      year: 2023,
    );
    expect(catalog.match(summary)?.id, 'anilist:154587');
    expect(catalog.match(summary, boundId: 'anilist:999999999'), isNull);
    expect(
      catalog.match(AnimeSummary.fromJson({...summary.toJson(), 'year': 2019})),
      isNull,
    );
    expect(
      catalog.match(
        AnimeSummary.fromJson({...summary.toJson(), 'title': '葬送的芙莉莲 第三季'}),
      ),
      isNull,
    );
    expect(
      catalog.match(AnimeSummary.fromJson({...summary.toJson(), 'year': null})),
      isNull,
    );
  });
  test('不接收网站自定义地址和无效播放列表编号', () {
    expect(GuestOption.fromId('abema', '19-171/../../redirect'), isNull);
    expect(GuestOption.fromId('muse_tw', 'PLabc'), isNull);
    expect(GuestOption.fromId('unknown', '1-1'), isNull);
    expect(WatchLink.parse('https://abema.tv/video/title/abc'), isNull);
  });
  testWidgets('游客片单独立于网络搜索，窄屏可在内置播放失败后选择浏览器', (tester) async {
    useMobileSize(tester);
    Uri? opened;
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          guestCatalogProvider.overrideWith((_) async => catalog),
          catalogRepositoryProvider.overrideWithValue(
            FakeCatalogRepository(error: 'offline'),
          ),
          openWatchLinkProvider.overrideWithValue((link) {
            opened = link.uri;
            return true;
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.tap(find.text('游客片单'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '蔚蓝档案');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsNothing);
    await tester.ensureVisible(find.text('Ani-One 中文').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ani-One 中文').first);
    await tester.pumpAndSettle();
    if (Platform.isWindows) {
      expect(opened, isNull);
      expect(find.text('无法打开内置播放器'), findsOneWidget);
      await tester.tap(find.byTooltip('在浏览器打开'));
      await tester.pumpAndSettle();
    }
    expect(opened?.host, 'www.youtube.com');
    expect(
      opened?.queryParameters['list'],
      'PLC18xlbCdwtTKmIcBFdi6KIzQGtn6Gz7i',
    );
    expect(tester.takeException(), isNull);
    await shutdownApp(tester);
  });
  testWidgets('关闭游客优先会保存偏好，综合搜索不再置顶，仍可单独使用片单', (tester) async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          guestCatalogProvider.overrideWith((_) async => catalog),
        ],
        child: const MaterialApp(home: MediaSourcesPage()),
      ),
    );
    await tester.pumpAndSettle();
    final switcher = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(switcher).value, isTrue);
    await tester.tap(switcher);
    await tester.pumpAndSettle();
    expect(
      await tester.runAsync(() => SettingsDao(db).get(guestFirstKey)),
      'off',
    );
    await shutdownApp(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          guestCatalogProvider.overrideWith((_) async => catalog),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                GuestResults(keyword: '蔚蓝档案'),
                GuestResults(keyword: '蔚蓝档案', only: true),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('免登录优先 · 候选片单'), findsNothing);
    expect(find.text('Ani-One 中文'), findsOneWidget);
    await shutdownApp(tester);
  });
}
