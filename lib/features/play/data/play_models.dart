import '../../danmaku/data/danmaku_models.dart';

/// 一条播放线路（次元城返回的 name/url）。
class PlayLine {
  const PlayLine({required this.name, required this.url, this.danmaku})
      : referer = null,
        networkTimeout = null,
        firstFrameTimeout = const Duration(seconds: 15);

  // HLS 首帧可能需要串行加载清单、分片。单次网络等待和首帧总等待分别限制。
  const PlayLine.guestHls({required this.name, required this.url, required String page})
      : referer = page,
        danmaku = null,
        networkTimeout = const Duration(seconds: 20),
        firstFrameTimeout = const Duration(seconds: 45);

  final String name;
  final String url;
  final String? referer;
  final Duration? networkTimeout;
  final Duration firstFrameTimeout;

  /// null 继承播放源，空集合明确禁用这条线路的全部弹幕。
  final Set<DanmakuSource>? danmaku;

  Set<DanmakuSource> allowedSources(Set<DanmakuSource> enabled,
      Set<DanmakuSource> supported, String sectionId) {
    final result = enabled.intersection(supported);
    if (danmaku != null) result.retainAll(danmaku!);
    if (sectionId.isEmpty) result.remove(DanmakuSource.server);
    return result;
  }

  @override
  String toString() => 'PlayLine($name)';
}

/// 解析 `/sections/{id}/play-url` 的返回。
///
/// 站点可能返回三种形状，这里都兼容：
/// - `{data: {name, url}}`
/// - `{data: [{name, url}, ...]}`
/// - `{data: {list: [{name, url}, ...]}}`
List<PlayLine> parsePlayLines(Object? data) {
  final lines = <PlayLine>[];

  void addOne(Object? raw) {
    if (raw is! Map) return;
    final map = raw.cast<String, dynamic>();
    final url = '${map['url'] ?? ''}'.trim();
    if (url.isEmpty) return;
    final name = '${map['name'] ?? map['title'] ?? '线路 ${lines.length + 1}'}';
    lines.add(PlayLine(name: name, url: url));
  }

  void walk(Object? node) {
    if (node is List) {
      for (final item in node) {
        addOne(item);
      }
      return;
    }
    if (node is Map) {
      final map = node.cast<String, dynamic>();
      if (map.containsKey('url')) {
        addOne(map);
        return;
      }
      for (final key in const ['list', 'lines', 'data', 'items']) {
        if (map.containsKey(key)) walk(map[key]);
      }
    }
  }

  walk(data);
  return lines;
}
