import 'dart:async';
import 'dart:collection';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/storage/daos.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
import '../catalog/data/airing_info.dart';
import '../catalog/data/show_links.dart';

DateTime shanghaiTime(DateTime now) =>
    now.toUtc().add(const Duration(hours: 8));
const dayNames = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

String? airTime(AnimeSummary show) {
  if (show.airing?.time != null) return show.airing!.time;
  final m = RegExp(r'(?:^|\D)([01]?\d|2[0-3]):([0-5]\d)')
      .firstMatch(show.status);
  return m == null ? null : '${m[1]!.padLeft(2, '0')}:${m[2]}';
}

List<AnimeSummary> onDay(Iterable<AnimeSummary> items, int day) =>
    items.where((s) => s.scheduled && s.broadcastDay == day).toList()
      ..sort((a, b) {
        final first = a.airing?.next;
        final second = b.airing?.next;
        if (first != null && second != null && first != second) {
          return first.compareTo(second);
        }
        if ((first == null) != (second == null)) return first == null ? 1 : -1;
        final byTime = (airTime(a) ?? '99:99').compareTo(airTime(b) ?? '99:99');
        return byTime != 0 ? byTime : a.title.compareTo(b.title);
      });

List<AnimeSummary> airingToday(Iterable<AnimeSummary> items, DateTime now) {
  final today = beijing(now);
  return onDay(items, today.weekday).where((show) {
    final next = show.airing?.next;
    if (next == null) return true;
    final local = beijing(next);
    return local.year == today.year &&
        local.month == today.month &&
        local.day == today.day;
  }).toList();
}

/// 每部番仅用已上线、能拿到播放地址的集号，排期和总集数不参与计数。
class CatchUp {
  const CatchUp(this.released, this.pending, this.next, this.unread);
  final List<int> released;
  final List<int> pending;
  final int? next;
  final bool unread;

  // 老番归档或重新进入追番列表时保留待追，不把历史分集当作刚刚更新。
  CatchUp forShow(AnimeSummary show, DateTime now) {
    final airing = show.airing;
    if (show.scheduled && show.broadcastDay != null ||
        airing?.recent(now) == true) {
      return this;
    }
    return CatchUp(released, pending, next, false);
  }

  static CatchUp? calculate(
    AnimeDetail detail,
    List<HistoryEntry> history, {
    required int seen,
    ShowLink? link,
  }) {
    final numbers = <int>{
      for (final ep in detail.episodes)
        if (ep.index > 0 && ep.sectionId.trim().isNotEmpty) ep.index,
    };
    if (link != null) {
      final total = link.catalog.totalEpisodes ?? 0;
      numbers.removeWhere(
        (n) =>
            link.toCatalog(n) < 1 || (total > 0 && link.toCatalog(n) > total),
      );
    }
    if (numbers.isEmpty) return null;
    final released = numbers.toList()..sort();
    final watched = <int>{};
    HistoryEntry? resume;
    for (final row in history) {
      if ('${row.source}:${row.bangumiId}' != detail.summary.id ||
          !numbers.contains(row.episode)) {
        continue;
      }
      if (row.durationSeconds > 0 &&
          row.positionSeconds * 10 >= row.durationSeconds * 9) {
        watched.add(row.episode);
      } else if (row.positionSeconds > 0 &&
          (resume == null || row.updatedAt.isAfter(resume.updatedAt))) {
        resume = row;
      }
    }
    final pending = released.where((n) => !watched.contains(n)).toList();
    return CatchUp(
      released,
      pending,
      resume?.episode ?? pending.firstOrNull,
      released.last > seen && !watched.contains(released.last),
    );
  }
}

String favoriteId(FavoriteEntry item) => '${item.source}:${item.bangumiId}';
final scheduledFavoritesProvider = Provider<Map<String, FavoriteEntry>>((ref) {
  final links = ref.watch(currentLinksProvider);
  final entries = ref.watch(favoritesProvider).valueOrNull ?? const [];
  return {for (final item in entries) links.canonical(favoriteId(item)): item};
});

/// 并发受限。切走、刷新或取消追番时，过期的排队任务不会再发请求。
class _Queue {
  int _active = 0;
  final _waiting = Queue<Completer<void>>();
  Future<T> run<T>(Future<T> Function() job) async {
    if (_active >= 3) {
      final wait = Completer<void>();
      _waiting.add(wait);
      await wait.future;
    } else {
      _active++;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _active--;
      }
    }
  }
}

final _queue = Provider((ref) => _Queue());
final _releases = FutureProvider.autoDispose.family<AnimeDetail?, String>((
  ref,
  id,
) async {
  final request = ref.watch(weeklyProvider);
  final week = request.isLoading ? null : request.asData?.value;
  if (week == null || week.offline) return null;
  final repo = ref.watch(catalogRepositoryProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return ref.read(_queue).run(() async {
    if (disposed) return null;
    // 已经离开站点周表的旧番可使用常规的详情缓存。
    final current = week.items.any((show) => show.id == id);
    final detail = await repo.detail(id, force: current);
    if (disposed || detail.summary.id != id || detail.episodes.isEmpty) {
      return null;
    }
    // 详情页和播放器可能还保留上次打开时的分集列表。
    final cachedDetail = animeDetailProvider(id);
    final cachedProgress = animeProgressProvider(id);
    if (ref.exists(cachedDetail)) ref.invalidate(cachedDetail);
    if (ref.exists(cachedProgress)) ref.invalidate(cachedProgress);
    return detail;
  });
});

String _readKey(String id) => 'weekly.read.v1:$id';
Future<void> markRead(SettingsDao dao, String id, int episode) =>
    dao.update(_readKey(id), (raw) {
      final previous = int.tryParse(raw ?? '') ?? 0;
      return (previous > episode ? previous : episode).toString();
    });

final _readProgress = StreamProvider.autoDispose.family<int, String>(
  (ref, id) => ref
      .watch(settingsDaoProvider)
      .watch(_readKey(id))
      .map((raw) => int.tryParse(raw ?? '') ?? 0),
);
final _watched = StreamProvider.autoDispose.family<List<HistoryEntry>, String>(
  (ref, id) => ref
      .watch(historyDaoProvider)
      .watchShow('cycani', int.parse(id.split(':').last)),
);

// 追番以本机收藏为准，换季后被站点移除的条目仍可继续补番。
List<AnimeSummary> trackingItems(
  List<AnimeSummary> items,
  Map<String, FavoriteEntry> favorites,
) {
  final byId = {for (final item in items) item.id: item};
  return [
    for (final entry in favorites.entries)
      if (entry.value.category == FavoriteCategory.watching.key &&
          entry.key.startsWith('cycani:') &&
          byId[entry.key]?.airing?.state != AiringState.upcoming)
        byId[entry.key] ??
            AnimeSummary(
              source: CatalogSource.cycani,
              sourceId: entry.key.split(':').last,
              title: entry.value.title,
              cover: entry.value.cover,
              totalEpisodes: entry.value.totalEpisodes,
              status: '已离开周表',
            ),
  ];
}

typedef UpdateList = ({
  Map<String, CatchUp> shows,
  int loading,
  int unavailable,
});
final updatesProvider = Provider.autoDispose<UpdateList>((ref) {
  final request = ref.watch(weeklyProvider);
  final week = request.isLoading ? null : request.asData?.value;
  final favorites = ref.watch(scheduledFavoritesProvider);
  final links = ref.watch(currentLinksProvider);
  final shows = <String, CatchUp>{};
  var loading = 0;
  var unavailable = 0;
  for (final show
      in week == null || week.offline
          ? const <AnimeSummary>[]
          : trackingItems(week.items, favorites)) {
    final id = show.id;
    final entry = favorites[id];
    if (entry == null ||
        entry.category != FavoriteCategory.watching.key ||
        show.source != CatalogSource.cycani ||
        int.tryParse(show.sourceId) == null) {
      continue;
    }
    final releases = ref.watch(_releases(id));
    final history = ref.watch(_watched(id));
    final seen = ref.watch(_readProgress(id));
    if (releases.isLoading || history.isLoading || seen.isLoading) {
      loading++;
      continue;
    }
    final detail = releases.asData?.value;
    final progress = detail == null || history.hasError || seen.hasError
        ? null
        : CatchUp.calculate(
            detail,
            history.requireValue,
            seen: seen.requireValue,
            link: links.fromCatalog(favoriteId(entry)),
          );
    if (progress == null) {
      unavailable++;
    } else {
      shows[id] = progress.forShow(show, DateTime.now());
    }
  }
  return (shows: shows, loading: loading, unavailable: unavailable);
});

final unreadCountProvider = Provider.autoDispose<int>(
  (ref) => ref.watch(
    updatesProvider.select((u) => u.shows.values.where((s) => s.unread).length),
  ),
);
