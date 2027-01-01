import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anime_client/core/network/api_client.dart';
import 'package:anime_client/features/play/data/play_models.dart';
import 'package:anime_client/features/play/player_page.dart'
    show playbackConfiguration;
import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/catalog/data/show_links.dart';
import 'package:anime_client/features/play/data/guest_sources.dart';
import 'package:anime_client/features/play/data/media_libraries.dart';
import 'package:anime_client/features/play/data/play_sources.dart';
import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/features/catalog/catalog_providers.dart';
import 'package:anime_client/features/catalog/data/guest_catalog.dart';
import 'package:anime_client/features/catalog/widgets/guest_results.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

const mainUrl = 'https://tx-safety-video.acfun.cn/test.m3u8';
const backup = 'https://ali-safety-video.acfun.cn/test.m3u8';

Map<String, dynamic> row(int n) => {
  'episodeName': '第$n 集',
  'itemId': 100 + n,
  'videoId': 200 + n,
  'bangumiId': 8,
  'paymentType': {'value': 0},
  'needPay': false,
};

String ac({List? items, Map? changes, String url = mainUrl}) {
  final show = {
    ...row(1),
    'online': 1,
    'bangumiTitle': '示例',
    'currentVideoInfo': {
      'id': 201,
      'ksPlayJson': jsonEncode({
        'adaptationSet': [
          {
            'representation': [
              {
                'url': url,
                'qualityLabel': '720P',
                'backupUrl': [backup, backup],
              },
              {'url': mainUrl, 'qualityLabel': '1080P+'},
            ],
          },
        ],
      }),
    },
    ...?changes,
  };
  final list = {
    'items': items ?? [row(1)],
    'result': 0,
  };
  return 'window.bangumiData = ${jsonEncode(show)};\nwindow.bangumiList = ${jsonEncode(list)};\n';
}

String xdm({
  int id = 5,
  String line = 'jsm3u8',
  String url = 'https://vv.jisuzyv.com/demo/index.m3u8',
}) {
  final table = [
    ['ShallowReactive', 1],
    {'data': 2},
    ['ShallowReactive', 3],
    {'episode-33': 4, 'video-5': 11, 'search-测试-': 18},
    {'id': 5, 'name': 6, 'video_id': 7, 'line': 8, 'source_type': 9, 'url': 10},
    33,
    '第12集完结',
    id,
    line,
    'jszy',
    url,
    {'id': 7, 'title': 12, 'category': 13, 'lines': 14},
    '测试',
    '日本/韩国动漫',
    [15],
    {'name': 8, 'source_type': 9, 'episodes': 16},
    [17],
    {'id': 5, 'name': 6},
    {'items': 19},
    [11],
  ];
  return '<script type="application/json" id="__NUXT_DATA__">${jsonEncode(table)}</script>';
}

class _GuestClient extends Fake implements ApiClient {
  _GuestClient(this.error);
  final ApiException error;
  int calls = 0;
  @override
  Duration get retryDelay => Duration.zero;
  @override
  Future<List<int>> getBytes(String url, {Map<String, String>? headers}) async {
    if (++calls == 1) throw error;
    return utf8.encode('成功');
  }
}

void main() {
  test('两个游客源允许通过现有代理读取 HLS，禁止清单加载本地文件', () {
    for (final id in ['acfun:8', 'xdm:8']) {
      final protocols = playbackConfiguration(id).protocolWhitelist;
      expect(protocols, containsAll(['https', 'tcp', 'tls', 'httpproxy']));
      expect(protocols, isNot(contains('file')));
    }
    expect(
      playbackConfiguration('cycani:8').protocolWhitelist,
      playbackConfiguration(null).protocolWhitelist,
    );
    expect(playbackConfiguration(null).protocolWhitelist, contains('file'));
  });

  test('游客 HLS 单独扩大网络与首帧等待，保留原有线路默认值', () {
    const standard = PlayLine(name: '本地', url: 'file:///a.mp4');
    const stream = PlayLine.guestHls(
      name: 'AcFun',
      url: mainUrl,
      page: 'https://www.acfun.cn/bangumi/aa8',
    );
    expect(standard.networkTimeout, isNull);
    expect(standard.firstFrameTimeout, const Duration(seconds: 15));
    expect(stream.networkTimeout, const Duration(seconds: 20));
    expect(stream.firstFrameTimeout, greaterThan(stream.networkTimeout!));
  });
  test('页面超时仅补试一次，拒绝访问或限流时直接停止并隐藏查询串', () async {
    final uri = Uri.https('xdmdm.com', '/search', {'q': 'private-query'});
    final retry = _GuestClient(ApiException('请求超时', retryable: true));
    expect(await guestReader(retry)(uri), '成功');
    expect(retry.calls, 2);
    for (final status in [401, 403, 429]) {
      final denied = _GuestClient(
        ApiException(
          '请求失败',
          statusCode: status,
          uri: uri.toString(),
          retryable: status == 429,
        ),
      );
      await expectLater(
        guestReader(denied)(uri),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'status', status)
              .having(
                (e) => e.toString(),
                'details',
                isNot(contains('private-query')),
              ),
        ),
      );
      expect(denied.calls, 1);
    }
  });
  test('直接进入播放器时，异步读取游客优先设置不会中断详情请求', () async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    final preference = StreamController<bool>();
    final request = Completer<String>();
    final started = Completer<void>();
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        guestFirstProvider.overrideWith((_) => preference.stream),
        acFunSourceProvider.overrideWithValue(
          AcFunSource((_) {
            if (!started.isCompleted) started.complete();
            return request.future;
          }, () async => []),
        ),
      ],
    );
    addTearDown(preference.close);
    addTearDown(scope.dispose);
    final pending = scope.read(animeDetailProvider('acfun:8').future);
    await started.future.timeout(const Duration(seconds: 5));
    preference.add(false);
    await scope.read(guestFirstProvider.future);
    await scope.pump();
    request.complete(ac());
    final detail = await pending.timeout(const Duration(seconds: 5));
    expect(detail.summary.id, 'acfun:8');
    expect(detail.episodes.single.index, 1);
  });
  test('综合搜索返回 AcFun 且不向 XDM 发请求', () async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    var calls = 0;
    final shows = AcFunSource.index(
      File('assets/acfun.json').readAsStringSync(),
    );
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        catalogAdaptersProvider.overrideWithValue([
          AcFunSource(
            (_) async => throw StateError('unexpected request'),
            () async => shows,
          ).adapter(true),
          XdmSource((_) async {
            calls++;
            return xdm();
          }).adapter,
        ]),
      ],
    );
    addTearDown(scope.dispose);
    final repo = scope.read(catalogRepositoryProvider);
    expect(repo.searchSources, [CatalogSource.acfun, CatalogSource.xdm]);
    expect((await repo.search('佐贺')).items.first.source, CatalogSource.acfun);
    expect(calls, 0);
  });
  testWidgets('游客片单直接提供第一集与选集入口，不提示无结果', (tester) async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          acfunIndexProvider.overrideWith(
            (_) async => AcFunSource.index('[["8","示例","cover.jpg",1,2]]'),
          ),
          guestCatalogProvider.overrideWith(
            (_) async => GuestCatalog.parse('[]'),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: GuestResults(keyword: '示例', only: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('播放第 1 集'), findsOneWidget);
    expect(find.text('选集'), findsOneWidget);
    expect(find.textContaining('暂未收录'), findsNothing);
    expect(find.text('重新读取游客片单'), findsNothing);
    await shutdownApp(tester);
  });
  const ep = AnimeEpisode(index: 1, sectionId: '8:101:201', title: '示例');
  AcFunSource acSource(String page) =>
      AcFunSource((_) async => page, () async => []);
  test('AcFun 片单统计一致，搜索在本地完成', () async {
    final all = AcFunSource.index(File('assets/acfun.json').readAsStringSync());
    expect(all.map((s) => s.id).toSet(), hasLength(27));
    expect(all.fold<int>(0, (sum, s) => sum + s.totalEpisodes!), 412);
    final adapter = AcFunSource(
      (_) => throw StateError('unexpected request'),
      () async => all,
    ).adapter(true);
    expect(
      (await adapter.search('佐贺', page: 1)).items.single.id,
      'acfun:5022161',
    );
    expect((await adapter.search('', page: 2)).items, isEmpty);
  });
  test('剔除付费、状态未知、花絮、重号及其他番剧，保留原始集数', () async {
    final page = ac(
      items: [
        row(1),
        {...row(2), 'needPay': true},
        {...row(3), 'paymentType': null},
        {...row(4), 'episodeName': '第4.5话'},
        row(5),
        row(5),
        {...row(6), 'bangumiId': 2},
        row(7),
        {
          ...row(8),
          'paymentType': {'value': 1},
        },
        {...row(9), 'episodeName': '花絮'},
      ],
    );
    final d = await acSource(page).detail('8');
    expect(d.episodes.map((e) => e.index), [1, 7]);
    expect(jsonEncode(d.toJson()), isNot(contains('m3u8')));
    expect(d.episodes.first.sectionId, ep.sectionId);
  });
  test('播放请求按条目定位并保留两条不同的线路', () async {
    final a = AcFunSource((uri) async {
      expect(uri.path, '/bangumi/aa8_0_101');
      return ac();
    }, () async => []);
    expect((await a.lines(ep)).map((l) => l.url), [mainUrl, backup]);
    await expectLater(a.detail('../8'), throwsFormatException);
  });
  test('重新核对付费状态、播放页集号与视频编号', () async {
    for (final m in [
      {'needPay': true},
      {'episodeName': '第2集'},
      {'itemId': 102},
      {'videoId': 111},
      {'bangumiId': 9},
      {'online': 0},
      {
        'currentVideoInfo': {'id': 202},
      },
    ]) {
      await expectLater(acSource(ac(changes: m)).lines(ep), throwsStateError);
    }
  });
  test('拦截伪域名、非 HTTPS、非清单和文件地址，保留可用备线', () async {
    for (final url in [
      'http://tx-safety-video.acfun.cn/x.m3u8',
      'https://tx-safety-video.acfun.cn.invalid/x.m3u8',
      'file:///x.m3u8',
      'https://u@tx-safety-video.acfun.cn/x.m3u8',
      'https://tx-safety-video.acfun.cn/x.html',
    ]) {
      expect((await acSource(ac(url: url)).lines(ep)).single.url, backup);
    }
  });
  test('关闭次元城不影响 AcFun', () async {
    final d = await acSource(ac()).detail('8');
    final plan = await MediaPlan.load([MediaLibrary.builtin.toggle()], d);
    expect(plan.merge(d.episodes).single.index, 1);
    expect(await plan.lines(1, () => acSource(ac()).lines(ep)), hasLength(2));
  });
  test('XDM 单独搜索、选集、完结集、播放核对和错误线路', () async {
    final paths = <String>[];
    final x = XdmSource((uri) async {
      paths.add(uri.path);
      return xdm();
    });
    final item = (await x.search('测试', page: 1)).items.single;
    final e = (await x.detail(item.sourceId)).episodes.single;
    expect(e.index, 12);
    expect(await x.lines(e), hasLength(1));
    expect(paths, ['/search', '/videos/5', '/watch/33']);
    for (final page in [
      xdm(line: 'jsyun'),
      xdm(id: 8),
      xdm(url: 'https://other.invalid/index.m3u8'),
    ]) {
      await expectLater(
        XdmSource((_) async => page).lines(e),
        throwsStateError,
      );
    }
  });
  test('自动匹配不会将番名发送给 XDM', () async {
    var requests = 0;
    final x = XdmSource((_) async {
      requests++;
      return xdm();
    });
    final registry = PlaybackSources([
      PlaySourceAdapter(
        catalog: x.adapter,
        lines: x.lines,
        canPlay: (_) => true,
        danmaku: const {},
      ),
    ]);
    final address = await registry.resolve(
      detail: const AnimeDetail(
        summary: AnimeSummary(
          source: CatalogSource.bili,
          sourceId: '8',
          title: '测试',
        ),
      ),
      episode: 12,
      links: const ShowLinks(),
      lookup: (_) async => throw StateError('unexpected lookup'),
    );
    expect(address, isNull);
    expect(requests, 0);
  });
}
