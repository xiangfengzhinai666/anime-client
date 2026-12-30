import 'package:anime_client/features/catalog/widgets/hero_carousel.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:anime_client/features/catalog/widgets/cover_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  testWidgets('宽屏首页轮播置顶，首屏可见续播进度和封面', (tester) async {
    final db = newMemoryDatabase();
    addTearDown(db.close);

    await HistoryDao(db).saveProgress(
      bangumiId: 2109,
      episode: 2,
      positionSeconds: 300,
      durationSeconds: 1420,
      title: '孤独摇滚！',
      cover: 'https://example.com/bocchi.jpg',
      source: 'cycani',
    );

    useDesktopSize(tester);
    await bootApp(tester, db);
    await tester.pump(const Duration(milliseconds: 200));

    final banner = tester.getRect(find.byType(HeroCarousel));
    expect(
      banner.bottom,
      lessThanOrEqualTo(tester.getTopLeft(find.text('继续观看')).dy),
    );
    expect(
      tester.getBottomLeft(find.textContaining('第 2 集').first).dy,
      lessThan(900),
    );
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('孤独摇滚！'), findsWidgets);
    expect(find.textContaining('第 2 集'), findsWidgets);
    // 有封面就渲染 CoverImage（不再只是占位图标）
    expect(find.byType(CoverImage), findsWidgets);

    await shutdownApp(tester);
  });

  testWidgets('窄屏轮播控件与详情按钮分离，切换后保留首屏顺序', (tester) async {
    useMobileSize(tester);
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await bootApp(tester, db);
    final banner = find.byType(HeroCarousel);
    final next = find.descendant(
      of: banner,
      matching: find.byIcon(Icons.chevron_right_rounded),
    );
    expect(
      tester.getRect(banner).bottom,
      lessThan(tester.getTopLeft(find.text('继续观看')).dy),
    );
    final details = find
        .descendant(of: banner, matching: find.text('查看详情'))
        .first;
    expect(tester.getRect(details).overlaps(tester.getRect(next)), isFalse);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await shutdownApp(tester);
  });
}
