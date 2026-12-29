import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/logging/app_logger.dart';
import '../../features/catalog/data/show_links.dart';
import '../../core/storage/app_database.dart';
import '../../core/storage/daos.dart';

/// 应用级 Provider 汇总。
///
/// 约定：
/// - 只有一个「数据源」入口（数据库 / 日志），其余 DAO 都从这里派生；
/// - 数据库实例在 main() 打开，通过 override 注入，便于测试替换成内存库。

final appLoggerProvider = Provider<AppLogger>((ref) => appLogger);

/// 必须在 `ProviderScope(overrides: ...)` 中注入，否则使用时报错。
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  throw UnimplementedError('appDatabaseProvider 需要在 main() 中 override');
});

final historyDaoProvider = Provider<HistoryDao>(
  (ref) => HistoryDao(ref.watch(appDatabaseProvider)),
);

final favoritesDaoProvider = Provider<FavoritesDao>(
  (ref) => FavoritesDao(ref.watch(appDatabaseProvider)),
);

final settingsDaoProvider = Provider<SettingsDao>(
  (ref) => SettingsDao(ref.watch(appDatabaseProvider)),
);

/// 首页最近观看。
final recentHistoryProvider = StreamProvider<List<HistoryEntry>>(
  (ref) => ref.watch(historyDaoProvider).watchLatestShows(limit: 3),
);

final historyCountProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(historyDaoProvider).watchShowCount(),
);

const historyPageSize = 20;
final historyLimitProvider = StateProvider.autoDispose<int>((ref) => historyPageSize);

final historyListProvider = StreamProvider.autoDispose<List<HistoryEntry>>((ref) {
  final limit = ref.watch(historyLimitProvider);
  return ref.watch(historyDaoProvider).watchLatestShows(limit: limit + 1);
});

final showLinkStoreProvider = Provider<ShowLinkStore>(
  (ref) => ShowLinkStore(ref.watch(settingsDaoProvider)),
);
final showLinksProvider = StreamProvider<ShowLinks>(
  (ref) => ref.watch(showLinkStoreProvider).watch(),
);
final currentLinksProvider = Provider<ShowLinks>(
  (ref) => ref.watch(showLinksProvider).valueOrNull ?? const ShowLinks(),
);

final _rawFavorites = StreamProvider<List<FavoriteEntry>>(
  (ref) => ref.watch(favoritesDaoProvider).watchAll(),
);

/// 有人工关联时以最近更新的记录为准，保留底层原始记录以便解绑。
final favoritesProvider = Provider<AsyncValue<List<FavoriteEntry>>>((ref) {
  final links = ref.watch(currentLinksProvider);
  return ref.watch(_rawFavorites).whenData((items) {
    final seen = <String>{};
    return items.where((e) => seen.add(links.canonical('${e.source}:${e.bangumiId}'))).toList();
  });
});

/// 主题模式控制器：读写在 settings 表，重启后保持。
class ThemeController extends StateNotifier<ThemeMode> {
  ThemeController(this._settings, this._logger) : super(ThemeMode.dark) {
    _restore();
  }

  static const String storageKey = 'theme_mode';

  final SettingsDao _settings;
  final AppLogger _logger;

  Future<void> _restore() async {
    try {
      final saved = await _settings.get(storageKey);
      if (!mounted || saved == null) return;
      state = _parse(saved);
    } catch (e, st) {
      _logger.error('theme', '读取主题设置失败', e, st);
    }
  }

  Future<void> setMode(ThemeMode mode) async {
    state = mode;
    try {
      await _settings.set(storageKey, mode.name);
      _logger.info('theme', '主题切换为 ${mode.name}');
    } catch (e, st) {
      _logger.error('theme', '保存主题设置失败', e, st);
    }
  }

  static ThemeMode _parse(String value) {
    return ThemeMode.values.firstWhere(
      (m) => m.name == value,
      orElse: () => ThemeMode.dark,
    );
  }
}

final themeModeProvider =
    StateNotifierProvider<ThemeController, ThemeMode>((ref) {
  return ThemeController(
    ref.watch(settingsDaoProvider),
    ref.watch(appLoggerProvider),
  );
});

/// 某番的追番状态（null = 未追）。
final favoriteStatusProvider =
    Provider.family<FavoriteCategory?, ({String source, int id})>((ref, key) {
  final items = ref.watch(favoritesProvider).valueOrNull ?? const [];
  final aliases = ref.watch(currentLinksProvider).members('${key.source}:${key.id}');
  for (final item in items) {
    if (aliases.contains('${item.source}:${item.bangumiId}')) {
      return FavoriteCategory.fromKey(item.category);
    }
  }
  return null;
});
