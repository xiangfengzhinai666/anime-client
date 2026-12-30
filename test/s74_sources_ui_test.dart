import 'package:anime_client/features/play/data/media_libraries.dart';
import 'package:anime_client/features/settings/media_sources_page.dart';
import 'package:anime_client/app/providers/app_providers.dart';
import 'package:anime_client/core/storage/daos.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

const dav = MediaLibrary(
  LibraryKind.webdav,
  'NAS',
  'https://example.org/media/',
);
const site = MediaLibrary.builtin;

void main() {
  testWidgets('播放源管理支持上移、关闭和移除，保留内置源', (tester) async {
    final db = newMemoryDatabase();
    addTearDown(db.close);
    await tester.runAsync(
      () =>
          SettingsDao(db)
              .set(MediaLibrary.key, MediaLibrary.encode([site, dav])),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: MediaSourcesPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('NAS'), findsOneWidget);
    await tester.tap(find.byTooltip('上移').last);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('NAS')).dy,
      lessThan(tester.getTopLeft(find.text('次元城')).dy),
    );
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch).last).value, isFalse);
    await tester.tap(find.byTooltip('移除配置，保留文件'));
    await tester.pumpAndSettle();
    expect(find.text('NAS'), findsNothing);
    expect(find.text('次元城'), findsOneWidget);
    await shutdownApp(tester);
  });
}
