import 'dart:convert';

import 'package:drift/drift.dart';

import 'app_database.dart';

/// 追番分类。存储用英文 key，展示用中文 label，两者解耦。
enum FavoriteCategory {
  want('want', '想看'),
  watching('watching', '在看'),
  watched('watched', '看过');

  const FavoriteCategory(this.key, this.label);

  final String key;
  final String label;

  static FavoriteCategory fromKey(String? key) {
    return FavoriteCategory.values.firstWhere(
      (e) => e.key == key,
      orElse: () => FavoriteCategory.want,
    );
  }
}

/// 观看历史读写。
class HistoryDao {
  HistoryDao(this._db);

  final AppDatabase _db;

  /// 记录/更新播放进度（同一番剧同一集只保留一条）。
  Future<void> saveProgress({
    required int bangumiId,
    required int episode,
    required int positionSeconds,
    required int durationSeconds,
    String title = '',
    String episodeTitle = '',
    String cover = '',
    String source = 'cycani',
  }) {
    // 时间戳相同时以最新 rowid 判定先后，整行数据由本方法提供。
    return _db.into(_db.historyEntries).insert(
          HistoryEntriesCompanion.insert(
            bangumiId: bangumiId,
            episode: episode,
            source: Value(source),
            title: Value(title),
            episodeTitle: Value(episodeTitle),
            cover: Value(cover),
            positionSeconds: Value(positionSeconds),
            durationSeconds: Value(durationSeconds),
            updatedAt: Value(DateTime.now()),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  /// 先选出每个来源、番剧最新的一集，再限制展示的番剧数量。
  Stream<List<HistoryEntry>> watchLatestShows({required int limit}) {
    final table = _db.historyEntries;
    return _db.customSelect('''
      WITH ranked AS (
        SELECT h.*, h.rowid AS seq, julianday(h.updated_at) AS stamp,
          ROW_NUMBER() OVER (
            PARTITION BY h.source, h.bangumi_id
            ORDER BY julianday(h.updated_at) DESC, h.rowid DESC
          ) AS rn
        FROM history_entries AS h
      )
      SELECT * FROM ranked WHERE rn = 1
      ORDER BY stamp DESC, seq DESC
      LIMIT ?
    ''', variables: [Variable.withInt(limit)], readsFrom: {table})
        .map((row) => table.map(row.data)).watch();
  }

  Stream<int> watchShowCount() => _db.customSelect('''
    SELECT COUNT(*) AS n FROM (
      SELECT 1 FROM history_entries GROUP BY source, bangumi_id
    )
  ''', readsFrom: {_db.historyEntries})
      .map((row) => row.read<int>('n')).watchSingle();

  /// 按番读取所有集的进度，避免最近观看的条数限制影响待追统计。
  Stream<List<HistoryEntry>> watchShow(String source, int id) {
    final query = _db.select(_db.historyEntries)
      ..where((t) => t.source.equals(source) & t.bangumiId.equals(id));
    return query.watch();
  }

  /// 最近观看，按更新时间倒序。
  Stream<List<HistoryEntry>> watchRecent({int limit = 30}) {
    final query = _db.select(_db.historyEntries)
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])
      ..limit(limit);
    return query.watch();
  }

  Future<List<HistoryEntry>> recent({int limit = 30}) {
    final query = _db.select(_db.historyEntries)
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])
      ..limit(limit);
    return query.get();
  }

  Future<HistoryEntry?> find(
    int bangumiId,
    int episode, {
    String source = 'cycani',
  }) {
    final query = _db.select(_db.historyEntries)
      ..where((t) =>
          t.bangumiId.equals(bangumiId) &
          t.episode.equals(episode) &
          t.source.equals(source));
    return query.getSingleOrNull();
  }

  Future<int> count() async {
    final expr = _db.historyEntries.bangumiId.count();
    final query = _db.selectOnly(_db.historyEntries)..addColumns([expr]);
    final row = await query.getSingle();
    return row.read(expr) ?? 0;
  }

  Future<int> removeEpisode(
    int bangumiId,
    int episode, {
    String source = 'cycani',
  }) {
    final stmt = _db.delete(_db.historyEntries)
      ..where((t) =>
          t.bangumiId.equals(bangumiId) &
          t.episode.equals(episode) &
          t.source.equals(source));
    return stmt.go();
  }

  Future<int> clearAll() => _db.delete(_db.historyEntries).go();
}

/// 追番列表读写。
class FavoritesDao {
  FavoritesDao(this._db);

  final AppDatabase _db;

  Future<void> upsert({
    required int bangumiId,
    required String title,
    String cover = '',
    FavoriteCategory category = FavoriteCategory.want,
    int totalEpisodes = 0,
    String source = 'cycani',
  }) {
    return _db.into(_db.favoriteEntries).insertOnConflictUpdate(
          FavoriteEntriesCompanion.insert(
            bangumiId: bangumiId,
            title: title,
            cover: Value(cover),
            category: Value(category.key),
            totalEpisodes: Value(totalEpisodes),
            source: Value(source),
            updatedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<int> remove(int bangumiId, {String source = 'cycani'}) {
    final stmt = _db.delete(_db.favoriteEntries)
      ..where((t) =>
          t.bangumiId.equals(bangumiId) & t.source.equals(source));
    return stmt.go();
  }

  Future<FavoriteEntry?> find(int bangumiId, {String source = 'cycani'}) {
    final query = _db.select(_db.favoriteEntries)
      ..where((t) =>
          t.bangumiId.equals(bangumiId) & t.source.equals(source));
    return query.getSingleOrNull();
  }

  /// 修改或移除已关联的追番记录，解除关联时仍保留原始条目。
  Future<void> editGroup(Set<String> ids, FavoriteCategory? category) =>
      _db.transaction(() async {
        for (final key in ids) {
          final parts = key.split(':');
          final id = int.tryParse(parts.last);
          if (id == null || parts.length != 2) continue;
          if (category == null) {
            await remove(id, source: parts.first);
          } else {
            final query = _db.update(_db.favoriteEntries)
              ..where((t) => t.source.equals(parts.first) & t.bangumiId.equals(id));
            await query.write(FavoriteEntriesCompanion(
              category: Value(category.key),
              updatedAt: Value(DateTime.now()),
            ));
          }
        }
      });

  Stream<List<FavoriteEntry>> watchAll() {
    final query = _db.select(_db.favoriteEntries)
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch();
  }

  Stream<List<FavoriteEntry>> watchByCategory(FavoriteCategory category) {
    final query = _db.select(_db.favoriteEntries)
      ..where((t) => t.category.equals(category.key))
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch();
  }

  Future<int> count() async {
    final expr = _db.favoriteEntries.bangumiId.count();
    final query = _db.selectOnly(_db.favoriteEntries)..addColumns([expr]);
    final row = await query.getSingle();
    return row.read(expr) ?? 0;
  }
}

/// 键值设置。
class SettingsDao {
  SettingsDao(this._db);

  final AppDatabase _db;

  Future<String?> get(String key) async {
    final query = _db.select(_db.settingEntries)
      ..where((t) => t.key.equals(key));
    final row = await query.getSingleOrNull();
    return row?.value;
  }

  Stream<String?> watch(String key) {
    final query = _db.select(_db.settingEntries)
      ..where((t) => t.key.equals(key));
    return query.watchSingleOrNull().map((row) => row?.value);
  }

  Future<void> set(String key, String value) {
    return _db.into(_db.settingEntries).insertOnConflictUpdate(
          SettingEntriesCompanion.insert(key: key, value: value),
        );
  }

  /// 在同一事务里读改写，防止两个窗口操作覆盖不同的匹配记录。
  Future<void> update(String key, String Function(String?) change) =>
      _db.transaction(() async {
        await set(key, change(await get(key)));
      });

  Future<int> remove(String key) {
    final stmt =
        _db.delete(_db.settingEntries)..where((t) => t.key.equals(key));
    return stmt.go();
  }
}

/// 元数据缓存（详情 JSON）。
class CatalogCacheDao {
  CatalogCacheDao(this._db);

  final AppDatabase _db;

  /// 默认 6 小时过期：番剧信息不会频繁变，但也不能永远陈旧。
  Future<Map<String, dynamic>?> get(
    String internalId, {
    Duration ttl = const Duration(hours: 6),
  }) async {
    final query = _db.select(_db.catalogCacheEntries)
      ..where((t) => t.internalId.equals(internalId));
    final row = await query.getSingleOrNull();
    if (row == null) return null;
    if (DateTime.now().difference(row.updatedAt) > ttl) return null;
    try {
      final decoded = jsonDecode(row.payload);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> put(String internalId, Map<String, dynamic> payload) {
    return _db.into(_db.catalogCacheEntries).insertOnConflictUpdate(
          CatalogCacheEntriesCompanion.insert(
            internalId: internalId,
            payload: jsonEncode(payload),
            updatedAt: DateTime.now(),
          ),
        );
  }

  Future<int> count() async {
    final expr = _db.catalogCacheEntries.internalId.count();
    final query = _db.selectOnly(_db.catalogCacheEntries)..addColumns([expr]);
    final row = await query.getSingle();
    return row.read(expr) ?? 0;
  }

  /// 清掉超过 [olderThan] 的缓存。
  ///
  /// 不直接用 SQL 比较时间字符串：DateTime 以 ISO 文本存储时，
  /// 小数位长度不同会导致字典序与时间序不一致（曾因此只删掉一半）。
  /// 数据量很小（几十~几百行），取回内存比较更稳妥。
  Future<int> prune({Duration olderThan = const Duration(days: 7)}) async {
    final cutoff = DateTime.now().subtract(olderThan);
    final rows = await _db.select(_db.catalogCacheEntries).get();
    final expired = rows
        .where((row) => row.updatedAt.isBefore(cutoff))
        .map((row) => row.internalId)
        .toList();
    if (expired.isEmpty) return 0;
    final stmt = _db.delete(_db.catalogCacheEntries)
      ..where((t) => t.internalId.isIn(expired));
    return stmt.go();
  }

  Future<int> clear() => _db.delete(_db.catalogCacheEntries).go();
}
