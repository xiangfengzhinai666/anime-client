enum AiringState { ongoing, paused, upcoming, ended, uncertain }

DateTime beijing(DateTime instant) =>
    instant.toUtc().add(const Duration(hours: 8));

class AiringInfo {
  const AiringInfo(
    this.state, {
    this.next,
    this.episode,
    this.ended,
    this.start,
    this.total,
    this.evidence = '',
    this.catalogId,
  });
  final AiringState state;
  final DateTime? next;
  final int? episode;
  final DateTime? ended;
  final DateTime? start;
  final int? total;
  final String evidence;
  final int? catalogId;

  bool recent(DateTime now) {
    if (state != AiringState.ended || ended == null) return false;
    final local = beijing(now);
    final age = DateTime.utc(
      local.year,
      local.month,
      local.day,
    ).difference(ended!).inDays;
    return age >= 0 && age < 14;
  }

  String? get time {
    if (next == null) return null;
    final n = beijing(next!);
    return '${n.hour.toString().padLeft(2, "0")}:${n.minute.toString().padLeft(2, "0")}';
  }

  String get label {
    final date = next == null ? null : beijing(next!);
    switch (state) {
      case AiringState.ongoing:
        if (date == null) return '连载中 · 时间待定';
        return '${date.month}/${date.day} $time${episode == null ? "" : " · 第 $episode 集"}';
      case AiringState.paused:
        return '暂停更新';
      case AiringState.upcoming:
        final first = date ?? start;
        return first == null ? '即将开播' : '${first.month}/${first.day} 开播';
      case AiringState.ended:
        return ended == null ? '已完结' : '${ended!.month}/${ended!.day} 完结';
      case AiringState.uncertain:
        return '放送状态待核实';
    }
  }

  Map<String, dynamic> toJson() => {
    'state': state.name,
    'next': next?.toIso8601String(),
    'episode': episode,
    'ended': ended?.toIso8601String(),
    'start': start?.toIso8601String(),
    'total': total,
    'evidence': evidence,
    if (catalogId != null) 'catalogId': catalogId,
  };

  factory AiringInfo.fromJson(Map<String, dynamic> row) => AiringInfo(
    AiringState.values.firstWhere(
      (s) => s.name == row['state'],
      orElse: () => AiringState.uncertain,
    ),
    next: DateTime.tryParse('${row["next"]}'),
    episode: row['episode'] as int?,
    ended: DateTime.tryParse('${row["ended"]}'),
    start: DateTime.tryParse('${row["start"]}'),
    total: row['total'] as int?,
    catalogId: row['catalogId'] as int?,
    evidence: row['evidence'] as String? ?? '',
  );
}
