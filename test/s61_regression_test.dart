import 'dart:convert';

import 'package:anime_client/core/security/token_vault.dart';
import 'package:anime_client/features/history/history_page.dart';
import 'package:flutter/material.dart';
import 'package:anime_client/features/danmaku/danmaku_settings.dart';
import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/source_match.dart';
import 'package:anime_client/features/play/play_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  late ProviderContainer container;
  setUp(() {
    final db = newMemoryDatabase();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  });

  Future<void> save(
    int id,
    int episode,
    int seconds, {
    String source = 'cycani',
  }) => container
      .read(historyDaoProvider)
      .saveProgress(
        bangumiId: id,
        episode: episode,
        source: source,
        positionSeconds: seconds,
        durationSeconds: 1440,
      );

  Future<int> resume(String id) =>
      readResumePosition(container.read(historyDaoProvider), id, 1);

  test('同编号不同来源的进度互不影响', () async {
    await save(77, 1, 325);
    expect(await resume('bili:77'), 0);
    expect(await resume('cycani:77'), 325);
    expect(await resume('77'), 0);
    expect(await resume('cycani:xyz'), 0);
  });

  test('同一会话重开或删除后读取最新进度', () async {
    await save(77, 1, 325);
    expect(await resume('cycani:77'), 325);
    await save(77, 1, 666);
    expect(await resume('cycani:77'), 666);
    await container.read(historyDaoProvider).removeEpisode(77, 1);
    expect(await resume('cycani:77'), 0);
  });

  test('第 51 条以外的进度也能续播', () async {
    await save(100, 1, 150);
    await container
        .read(appDatabaseProvider)
        .customStatement(
          "UPDATE history_entries SET updated_at = '2000-01-01T00:00:00Z' WHERE bangumi_id = 100",
        );
    for (var i = 101; i < 154; i++) {
      await save(i, 1, 60);
    }
    expect(await resume('cycani:100'), 150);
  });

  test('首页先按番分组，再取最近记录', () async {
    await save(7, 1, 60, source: 'bili');
    await container
        .read(appDatabaseProvider)
        .customStatement(
          "UPDATE history_entries SET updated_at = '2000-01-01T00:00:00Z'",
        );
    for (var i = 1; i <= 23; i++) {
      await save(7, i, 60);
    }
    final recent = await container.read(recentHistoryProvider.future);
    expect(recent.map((e) => e.source), ['cycani', 'bili']);
    expect(recent.first.episode, 23);
  });

  test('历史统计和下一页都能超过 20 部，同秒更新时最近重看的集排在前面', () async {
    final dao = container.read(historyDaoProvider);
    for (var id = 1; id <= 24; id++) {
      await save(id, 1, 40);
    }
    await save(24, 2, 90);
    await save(24, 1, 100);
    await container
        .read(appDatabaseProvider)
        .customStatement(
          "UPDATE history_entries SET updated_at = '2000-01-01T00:00:00Z'",
        );
    expect(await dao.watchShowCount().first, 24);
    expect(await dao.watchLatestShows(limit: 20).first, hasLength(20));
    final all = await dao.watchLatestShows(limit: 40).first;
    expect(all, hasLength(24));
    expect(all.first.positionSeconds, 100);
  });

  testWidgets('历史页加载第二页后可见最早一部番', (tester) async {
    useDesktopSize(tester);
    await tester.runAsync(() async {
      for (var id = 1; id <= 24; id++) {
        await save(id, 1, 60);
      }
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: HistoryPage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.scrollUntilVisible(find.text('加载更多'), 400);
    expect(find.text('番剧 1'), findsNothing);
    await tester.tap(find.text('加载更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.scrollUntilVisible(find.text('番剧 1'), 300);
    expect(find.text('番剧 1'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    await shutdownApp(tester);
  });

  AnimeSummary show(String title, {int year = 2025}) => AnimeSummary(
    source: CatalogSource.cycani,
    sourceId: '10',
    title: title,
    year: year,
    totalEpisodes: 12,
  );

  test('相同年份和集数不足以匹配番剧', () {
    expect(isReliableMatch(show('孤独摇滚'), show('葬送的芙莉莲')), isFalse);
    expect(isReliableMatch(show('孤独摇滚！'), show('孤独摇滚')), isTrue);
  });

  test('错误季号、剧场版和过远年份不得自动匹配', () {
    final wanted = show('某部作品 第二季');
    final wrong = show('某部作品 第三季');
    expect(isReliableMatch(wanted, wrong), isFalse);
    expect(pickReliableCandidate(wanted, [wrong]), isNull);
    expect(pickReliableCandidate(wanted, [wrong, wanted]), same(wanted));
    expect(isReliableMatch(show('某部作品'), show('某部作品 剧场版')), isFalse);
    expect(isReliableMatch(wanted, show(wanted.title, year: 2019)), isFalse);
  });

  test('同季标题兼容不同标法，拒绝错季及不同 Part，忽略重复候选', () {
    final wanted = show('某部作品 第二季');
    final sameSeason = show('某部作品 Season 2');
    expect(isReliableMatch(wanted, sameSeason), isTrue);
    expect(isReliableMatch(wanted, show('某部作品 S3')), isFalse);
    expect(isReliableMatch(show('某部作品 Part 1'), show('某部作品 Part 2')), isFalse);
    expect(rankedMatches(wanted, [sameSeason, sameSeason]), hasLength(1));
  });

  test('播放器和弹幕只取指定集，缺集时不回落到第一集', () {
    const eps = [
      AnimeEpisode(index: 1, title: '第一集', cid: 1),
      AnimeEpisode(index: 3, title: '第三集', cid: 3),
    ];
    expect(episodeByIndex(eps, 2), isNull);
    expect(episodeByIndex(eps, 3)?.cid, 3);
    expect(episodeByIndex(const [], 1), isNull);
  });

  test('旧密钥迁入凭据管理器后从设置移除，清空后不再恢复', () async {
    final vault = _Vault();
    final scope = ProviderContainer(
      parent: container,
      overrides: [
        tokenVaultProvider.overrideWithValue(vault),
        danmakuSettingsProvider.overrideWith(
          (ref) => DanmakuSettingsNotifier(ref),
        ),
      ],
    );
    addTearDown(scope.dispose);
    final dao = scope.read(settingsDaoProvider);
    await dao.set(
      'danmaku.settings',
      jsonEncode({
        'dandanplayAppId': 'demo',
        'dandanplayAppSecret': 'test-value',
        'opacity': 0.6,
      }),
    );
    final notifier = scope.read(danmakuSettingsProvider.notifier);
    await notifier.ready;
    expect(vault.value, 'test-value');
    expect(await dao.get('danmaku.settings'), isNot(contains('test-value')));
    expect(scope.read(danmakuSettingsProvider).opacity, 0.6);
    await notifier.setDandanplay('demo2', 'test-next');
    expect(vault.value, 'test-next');
    expect(await dao.get('danmaku.settings'), isNot(contains('test-next')));
    await notifier.setDandanplay('', '');
    expect(vault.value, isNull);
    expect(scope.read(danmakuSettingsProvider).dandanplayAppId, isEmpty);
  });

  test('凭据写入失败时保留旧设置，便于重试', () async {
    final vault = _Vault()..fail = true;
    final scope = ProviderContainer(
      parent: container,
      overrides: [
        tokenVaultProvider.overrideWithValue(vault),
        danmakuSettingsProvider.overrideWith(
          (ref) => DanmakuSettingsNotifier(ref),
        ),
      ],
    );
    addTearDown(scope.dispose);
    final dao = scope.read(settingsDaoProvider);
    final old = jsonEncode({
      'dandanplayAppId': 'demo',
      'dandanplayAppSecret': 'test-value',
    });
    await dao.set('danmaku.settings', old);
    final notifier = scope.read(danmakuSettingsProvider.notifier);
    await notifier.ready;
    await notifier.setOpacity(0.4);
    expect(await dao.get('danmaku.settings'), old);
  });
}

class _Vault implements TokenVault {
  String? value;
  bool fail = false;

  @override
  Future<void> write(String key, String input) async {
    if (fail) throw StateError('credential store unavailable');
    value = input;
  }

  @override
  Future<String?> read(String key) async => value;

  @override
  Future<void> delete(String key) async {
    value = null;
  }
}
