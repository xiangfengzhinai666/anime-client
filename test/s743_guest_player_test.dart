import 'dart:async';
import 'dart:io';

import 'package:anime_client/features/catalog/data/guest_catalog.dart';
import 'package:anime_client/features/catalog/widgets/guest_results.dart';
import 'package:anime_client/features/play/data/line_session.dart';
import 'package:anime_client/features/play/data/public_short.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  final show = GuestCatalog.parse(File('assets/guest.json').readAsStringSync())
      .search('蔚蓝档案')
      .first;
  const channel = MethodChannel('anime_client/guest');
  final calls = <MethodCall>[];
  Future<void> launch(
    WidgetTester tester,
    Future<bool> Function() reply,
  ) async {
    calls.clear();
    useMobileSize(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'open') return reply();
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: GuestButtons(show: show)),
        ),
      ),
    );
    await tester.tap(find.text('Ani-One 中文'));
    await tester.pump();
    await tester.pump();
  }

  test('短片按固定 ID 和片名检索，拒绝地址、未知编号及纯符号', () {
    expect(PublicShort.search('动物奥林匹克'), [PublicShort.olympics]);
    expect(PublicShort.search('太郎さん'), [PublicShort.train]);
    expect(PublicShort.search('Kobu-tori'), [PublicShort.oldMan]);
    expect(PublicShort.search('!!!'), isEmpty);
    expect(PublicShort.byId('https://example.org/a'), isNull);
    expect(PublicShort.byId(null), isNull);
    expect(PublicShort.byId('train'), PublicShort.train);
  });

  test('每部影片仅有同一原片对应的高清和流畅两条线路，错误不会循环', () {
    for (final film in PublicShort.values) {
      final lines = film.lines;
      final session = LineSession(lines);
      for (final line in lines) {
        final uri = Uri.parse(line.url);
        expect(uri.scheme, 'https');
        expect(uri.host, 'upload.wikimedia.org');
        expect(uri.hasQuery, isFalse);
        expect(line.danmaku, isEmpty);
      }
      expect(lines.last.url, contains('/transcoded/${film.path}/'));
      expect(session.next(), 0);
      session.fail(0, '等待首帧超时');
      expect(session.next(), 1);
      expect(session.next(), isNull);
    }
  });

  if (!Platform.isWindows) return;

  testWidgets('内置选集、切平台、返回会释放页面，窄屏没有溢出', (tester) async {
    await launch(tester, () async => true);
    expect(calls.single.arguments, show.options[0].link.uri.toString());
    await tester.tap(find.byTooltip('换到 Ani-One Asia'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, show.options[1].link.uri.toString());
    await tester.tap(find.byTooltip('换到 ABEMA · 日本'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, show.options[2].link.uri.toString());
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(calls.last.method, 'close');
    expect(tester.takeException(), isNull);
  });

  testWidgets('失败后可直接换到下一平台，无需登录或打开浏览器', (tester) async {
    await launch(tester, () async => calls.length > 1);
    await tester.pumpAndSettle();
    expect(find.text('无法打开内置播放器'), findsOneWidget);
    await tester.tap(find.text('试试 Ani-One Asia'));
    await tester.pumpAndSettle();
    expect(calls.map((call) => call.method), ['open', 'close', 'open']);
    expect(calls.last.arguments, show.options[1].link.uri.toString());
    expect(find.text('无法打开内置播放器'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
  });

  testWidgets('前一个页面的迟到失败不会覆盖新平台', (tester) async {
    final first = Completer<bool>();
    await launch(
      tester,
      () => calls.length == 1 ? first.future : Future.value(true),
    );
    await tester.tap(find.byTooltip('换到 Ani-One Asia'));
    await tester.pumpAndSettle();
    first.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('无法打开内置播放器'), findsNothing);
    expect(calls.last.method, 'open');
    await tester.pageBack();
    await tester.pumpAndSettle();
  });

  testWidgets('页面超时关闭原生会话，重试可恢复', (tester) async {
    final first = Completer<bool>();
    await launch(
      tester,
      () => calls.length == 1 ? first.future : Future.value(true),
    );
    await tester.pump(const Duration(seconds: 26));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'close');
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开内置播放器'), findsNothing);
    first.complete(true);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(calls.last.method, 'close');
  });
}
