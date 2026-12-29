import 'catalog_models.dart';

/// 换源匹配：给「从别的站点的条目」找「能播放的条目」。
///
/// 站点搜索对标题很敏感（多一个「。」就 0 结果），所以这里做两件事：
/// 1. 生成多个候选查询词，从精确到宽松依次尝试；
/// 2. 对搜到的候选打分，避免挑到剧场版/别的季。

/// 生成查询词变体（按从精确到宽松的顺序）。
Iterable<String> titleQueryVariants(String raw) sync* {
  final base = raw.trim();
  if (base.isEmpty) return;

  final seen = <String>{};
  final variants = <String>[base];

  // 去掉结尾标点
  final noPunct =
      base.replaceAll(RegExp(r'[。！？!?、，,\.·…\s]+$'), '').trim();
  if (noPunct.isNotEmpty) variants.add(noPunct);

  // 去掉「第N季 / Season N」这类后缀
  final noSeason = noPunct
      .replaceAll(RegExp(r'第[一二三四五六七八九十0-9]+季'), '')
      .replaceAll(RegExp(r'\bSeason\s*\d+\b', caseSensitive: false), '')
      .trim();
  if (noSeason.isNotEmpty) variants.add(noSeason);

  // 去掉括号内容（（中配版）之类）
  final noBracket =
      noSeason.replaceAll(RegExp(r'[（(【\[].*?[）)】\]]'), '').trim();
  if (noBracket.isNotEmpty) variants.add(noBracket);

  // 逐步截短：站点搜索是子串匹配，短一点往往能命中
  for (final length in const [8, 6, 4, 3]) {
    if (noBracket.length > length) {
      variants.add(noBracket.substring(0, length));
    }
  }

  for (final v in variants) {
    if (v.isNotEmpty && seen.add(v)) yield v;
  }
}

/// 从标题里取「第 N 季」的 N（没有就返回 null）。
int? seasonNumber(String title) {
  final cn = RegExp(r'第([一二三四五六七八九十0-9]+)季').firstMatch(title);
  if (cn != null) {
    const digits = {
      '一': 1, '二': 2, '三': 3, '四': 4, '五': 5,
      '六': 6, '七': 7, '八': 8, '九': 9, '十': 10,
    };
    final raw = cn.group(1)!;
    return int.tryParse(raw) ?? digits[raw];
  }
  final en = RegExp(r'\b(?:Season|S)\s*(\d+)\b', caseSensitive: false)
      .firstMatch(title);
  if (en != null) return int.tryParse(en.group(1)!);
  return null;
}

/// 给候选条目打分：同年份、集数接近、非剧场版、标题相似 → 越像分越高。
int matchScore(AnimeSummary wanted, AnimeSummary candidate) {
  var score = 0;

  // 剧场版 / 总集篇优先级最低
  if (RegExp(r'剧场版|劇場版|总集篇|總集篇|Movie|The Movie|Fine|完结篇|完\b')
      .hasMatch(candidate.title)) {
    score -= 6;
  }

  if (wanted.year != null && candidate.year != null) {
    final gap = (wanted.year! - candidate.year!).abs();
    if (gap == 0) {
      score += 5;
    } else if (gap <= 1) {
      score += 2;
    } else {
      score -= 4;
    }
  }

  final wantedEpisodes = wanted.totalEpisodes ?? 0;
  final candidateEpisodes = candidate.totalEpisodes ?? 0;
  if (wantedEpisodes > 0 && candidateEpisodes > 0) {
    final gap = (wantedEpisodes - candidateEpisodes).abs();
    if (gap == 0) {
      score += 4;
    } else if (gap <= 2) {
      score += 1;
    } else {
      score -= 2;
    }
    // 集数不到对方一半：多半是预告/特番，而不是正片
    if (candidateEpisodes * 2 < wantedEpisodes) score -= 4;
  }

  // 「第 N 季」必须对得上，否则会拿第二季弹幕给第一季
  final wantedSeason = seasonNumber(wanted.title);
  final candidateSeason = seasonNumber(candidate.title);
  if (wantedSeason != null && candidateSeason != null) {
    if (wantedSeason == candidateSeason) {
      score += 4;
    } else {
      score -= 5;
    }
  } else if (wantedSeason == null && candidateSeason != null) {
    score -= 5;
  } else if (wantedSeason != null && candidateSeason == null) {
    score -= 1;
  }

  if (TitleMatcher.similar(wanted.title, candidate.title)) score += 2;
  if (wanted.title.trim() == candidate.title.trim()) score += 2;

  return score;
}

/// 从候选里挑最像的一部；候选为空返回 null。
AnimeSummary? pickBestCandidate(
  AnimeSummary wanted,
  List<AnimeSummary> candidates,
) {
  if (candidates.isEmpty) return null;
  AnimeSummary? best;
  var bestScore = -1 << 30;
  for (final candidate in candidates) {
    final score = matchScore(wanted, candidate);
    if (score > bestScore) {
      bestScore = score;
      best = candidate;
    }
  }
  return best;
}

/// 匹配是否可信。用来挡住"学生会也有洞 → 学生会的一己之见"这种张冠李戴：
/// 年份差超过 2 年直接否掉，分数太低也不接受。
bool isReliableMatch(AnimeSummary wanted, AnimeSummary candidate) {
  if (wanted.year != null && candidate.year != null) {
    if ((wanted.year! - candidate.year!).abs() > 2) return false;
  }
  final a = seasonNumber(wanted.title);
  final b = seasonNumber(candidate.title);
  if ((a ?? 1) != (b ?? 1)) return false;
  final movie = RegExp(r'剧场版|劇場版|\bmovie\b', caseSensitive: false);
  if (movie.hasMatch(wanted.title) != movie.hasMatch(candidate.title)) {
    return false;
  }
  // 同一季的不同标法可以匹配，但「第二季」这类通用副标题不算片名。
  String baseTitle(String title) => TitleMatcher.normalize(title
      .replaceAll(RegExp(r'第[一二三四五六七八九十0-9]+季'), '')
      .replaceAll(RegExp(r'\b(?:Season|S)\s*\d+\b', caseSensitive: false), ''));
  final titles = [wanted.title, wanted.subtitle].map(baseTitle);
  final aliases = [candidate.title, candidate.subtitle].map(baseTitle);
  final related = titles.any((left) => left.isNotEmpty && aliases.any((right) {
    if (left == right) return true;
    if (left.length < 4 || right.length < 4) return false;
    // 不允许把续作编号、Part 1/2 的差异当成单个错字。
    if (left.replaceAll(RegExp(r'\D'), '') != right.replaceAll(RegExp(r'\D'), '')) {
      return false;
    }
    return TitleMatcher.similar(left, right);
  }));
  return related && matchScore(wanted, candidate) >= 5;
}

/// 重复搜索词可能命中同一条目，按源和 ID 去重后再挑选分集。
List<AnimeSummary> rankedMatches(
  AnimeSummary wanted,
  Iterable<AnimeSummary> candidates,
) {
  final seen = <String>{};
  return candidates.where((item) =>
      isReliableMatch(wanted, item) && seen.add(item.id)).toList()
    ..sort((a, b) => matchScore(wanted, b).compareTo(matchScore(wanted, a)));
}

/// 先排除不可信的候选，避免兜底搜索时强行选中错误条目。
AnimeSummary? pickReliableCandidate(
  AnimeSummary wanted,
  Iterable<AnimeSummary> candidates,
) => pickBestCandidate(wanted,
    candidates.where((item) => isReliableMatch(wanted, item)).toList());
