import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/danmaku/data/danmaku_repository.dart';
import 'package:anime_client/features/danmaku/danmaku_settings.dart';

import 'package:anime_client/core/storage/app_database.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/danmaku/danmaku_providers.dart';
import 'package:anime_client/features/danmaku/data/danmaku_models.dart';
import 'package:anime_client/features/play/data/line_session.dart';
import 'package:anime_client/features/play/data/play_models.dart';
import 'package:flutter_test/flutter_test.dart';

const a = PlayLine(name: 'A', url: 'first');
const b = PlayLine(name: 'B', url: 'second');
const c = PlayLine(name: 'C', url: 'third');

class _DanmakuLog implements DanmakuRepository {
  final requests = <(Set<DanmakuSource>, int?)>[];
  @override
  Future<DanmakuBundle> load({
    required Future<int?> biliCid,
    required String sectionId,
    required int episodeIndex,
    required AnimeSummary summary,
    required Set<DanmakuSource> sources,
    String? dandanplayAppId,
    String? dandanplayAppSecret,
  }) async {
    requests.add((sources, await biliCid));
    return DanmakuBundle.empty;
  }
}

void main() {
  test('切换同一集的不同线路时按需请求对应的弹幕，禁用时不发请求', () async {
    final database = AppDatabase.memory();
    final log = _DanmakuLog();
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        danmakuRepositoryProvider.overrideWithValue(log),
        episodeMetaProvider.overrideWith(
          (ref, id) async => const {
            13: AnimeEpisode(index: 1, title: '映射到第二季第一集', cid: 77),
          },
        ),
      ],
    );
    addTearDown(() async {
      scope.dispose();
      await database.close();
    });
    await scope.read(danmakuSettingsProvider.notifier).ready;
    const summary = AnimeSummary(
      source: CatalogSource.cycani,
      sourceId: '1',
      title: '测试',
    );
    Future<void> switchTo(Set<DanmakuSource> allowed) async {
      final query = (
        internalId: summary.id,
        sectionId: '13',
        episode: 13,
        summary: summary,
        line: PlayLine(name: 'test', url: 'test', danmaku: allowed),
      );
      await scope.read(danmakuBundleProvider(query).future);
    }

    await switchTo({DanmakuSource.server});
    await switchTo({DanmakuSource.bilibili});
    await switchTo({});
    expect(log.requests.length, 2);
    expect(log.requests[0].$1, {DanmakuSource.server});
    expect(log.requests[0].$2, isNull);
    expect(log.requests[1].$1, {DanmakuSource.bilibili});
    expect(log.requests[1].$2, 77);
  });
  test('先试记住的名称，线路顺序变化后仍能找到；本轮不重复', () {
    final first = LineSession([a, b, c]);
    final next = LineSession([c, a, b], preferred: first.safeName(b));
    expect(
      [next.next(), next.next(), next.next(), next.next()],
      [2, 0, 1, null],
    );
    expect(LineSession([a, c], preferred: 'B').next(), 0);
    expect(LineSession([a, b], preferred: 'B', selected: 0).next(), 0);
  });
  test('冲突名称和含签名的链接不会被保存或显示在错误报告里', () {
    const bad = PlayLine(name: 'https://example.org/a?sig=private', url: 'u');
    final session = LineSession([bad, b, b]);
    expect(session.safeName(b), isNull);
    expect(session.safeName(bad), isNull);
    session.fail(0, lineError('403 ${bad.name}'));
    session.fail(1, lineError('404 ${bad.name}'));
    expect(session.report, '线路 1 · 访问被拒绝，请重新获取线路\n线路 2 · 视频不存在');
  });
  test('首帧前异步失败后切下一条，过期回调不影响新线路', () async {
    final first = FrameProbe();
    final stale = Completer<void>();
    final result = first.run(() => stale.future);
    first.fail('codec error');
    expect(await result, '视频解码失败');
    final next = FrameProbe();
    final frame = Completer<void>();
    final second = next.run(() => frame.future);
    stale.completeError(StateError('delayed'));
    frame.complete();
    expect(await second, isNull);
  });
  test('超时、同步异常、离开播放器均结束等待', () async {
    final pending = Completer<void>();
    expect(
      await FrameProbe().run(() => pending.future, timeout: Duration.zero),
      '等待首帧超时',
    );
    expect(await FrameProbe().run(() => throw StateError('404')), '视频不存在');
    final probe = FrameProbe();
    final result = probe.run(() => pending.future);
    probe.cancel();
    expect(await result, '已取消');
    pending.complete();
  });
  test('线路、播放源和用户共同决定弹幕，切线后可清空，不改变原始集合', () {
    const server = DanmakuSource.server;
    const bili = DanmakuSource.bilibili;
    const all = {server, bili};
    const onlyBili = PlayLine(name: 'B', url: '2', danmaku: {bili});
    const none = PlayLine(name: 'C', url: '3', danmaku: {});
    expect(a.allowedSources(all, all, '1'), all);
    expect(a.allowedSources(all, all, ''), {bili});
    expect(onlyBili.allowedSources(all, all, '1'), {bili});
    expect(onlyBili.allowedSources({server}, all, '1'), isEmpty);
    expect(onlyBili.allowedSources(all, {server}, '1'), isEmpty);
    expect(none.allowedSources(all, all, '1'), isEmpty);
    expect(a.allowedSources(all, all, '1'), all);
  });
  test('弹幕偏移按番独立保存，连续点击不丢失，可以复位并限制范围', () async {
    final db = AppDatabase.memory();
    addTearDown(db.close);
    final dao = SettingsDao(db);
    final timing = DanmakuTiming(dao, 'cycani:1');
    await Future.wait([timing.adjust(-500), timing.adjust(-500)]);
    expect(await DanmakuTiming(dao, 'cycani:1').watch().first, -1000);
    expect(await DanmakuTiming(dao, 'cycani:2').watch().first, 0);
    await timing.adjust(200000);
    expect(await timing.watch().first, 120000);
    await timing.adjust(-300000);
    expect(await timing.watch().first, -120000);
    await timing.reset();
    expect(await timing.watch().first, 0);
  });
}
