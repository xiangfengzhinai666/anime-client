/// Only known HTTPS playback pages can be opened, including from disk cache.
/// Never infer episode numbers from list position or from danmaku CIDs.
class WatchLink {
  const WatchLink._(this.site, this.uri, this.episode);
  final String site;
  final Uri uri;
  final int? episode;

  static const _sites = {
    'bilibili.com': ('B站', ['bangumi/play/']),
    'bilibili.tv': ('Bilibili TV', ['media/', 'play/']),
    'crunchyroll.com': ('Crunchyroll', ['series/', 'watch/']),
    'netflix.com': ('Netflix', ['title/', 'watch/']),
    'hulu.com': ('Hulu', ['series/', 'watch/']),
    'primevideo.com': ('Prime Video', ['detail/']),
    'abema.tv': ('ABEMA', ['video/title/']),
    'youtube.com': ('YouTube', ['playlist', 'watch']),
    'hidive.com': ('HIDIVE', ['season/', 'tv/', 'video/']),
    'iq.com': ('爱奇艺国际版', ['album/', 'play/']),
  };

  static WatchLink? parse(Object? value, {int? episode}) {
    if (value is! String ||
        value.length > 2048 ||
        RegExp(r'[\x00-\x20\\"]').hasMatch(value) ||
        (episode != null && episode < 1)) {
      return null;
    }
    final u = Uri.tryParse(value);
    if (u == null ||
        !{'http', 'https'}.contains(u.scheme) ||
        u.userInfo.isNotEmpty ||
        u.hasPort ||
        u.hasFragment) {
      return null;
    }
    final host = u.host.replaceFirst(RegExp(r'^www\.'), '');
    final spec = _sites[host];
    if (spec == null) {
      return null;
    }
    final path = u.path.replaceFirst(
      RegExp(r'^/(?:[a-z]{2}(?:-[a-zA-Z]{2})?/)?'),
      '',
    );
    if (!spec.$2.any(path.startsWith)) {
      return null;
    }
    if (host == 'bilibili.com' &&
        !RegExp(r'^bangumi/play/(?:ep|ss)[1-9]\d*$').hasMatch(path)) {
      return null;
    }
    if (host == 'abema.tv' &&
        (u.host != host ||
            !RegExp(r'^/video/title/[0-9]+-[0-9]+$').hasMatch(u.path))) {
      return null;
    }
    if (host == 'youtube.com') {
      final key = path == 'playlist'
          ? 'list'
          : path == 'watch'
          ? 'v'
          : '';
      final id = u.queryParameters[key];
      if (key.isEmpty ||
          id == null ||
          !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
        return null;
      }
      return WatchLink._(
        spec.$1,
        Uri.https('www.youtube.com', '/$path', {key: id}),
        episode,
      );
    }
    return WatchLink._(
      spec.$1,
      Uri.parse('https://${u.host}${u.path}'),
      episode,
    );
  }

  Map<String, dynamic> toJson() => {'url': uri.toString(), 'episode': episode};
  static List<WatchLink> fromCache(Object? list) => [
    if (list is List)
      for (final item in list.whereType<Map>())
        ?parse(item['url'], episode: item['episode'] as int?),
  ];

  static List<WatchLink> bili(String season, Object? raw) {
    final entries = <int, WatchLink>{};
    if (raw is List) {
      for (final ep in raw.whereType<Map>()) {
        final n = int.tryParse('${ep['title']}');
        final id = int.tryParse('${ep['id'] ?? ep['ep_id']}');
        if (n == null || n <= 0 || id == null || id <= 0) continue;
        entries.putIfAbsent(
          n,
          () =>
              parse('https://www.bilibili.com/bangumi/play/ep$id', episode: n)!,
        );
      }
    }
    return [
      if (RegExp(r'^[1-9]\d*$').hasMatch(season))
        parse('https://www.bilibili.com/bangumi/play/ss$season')!,
      ...entries.values,
    ];
  }

  static List<WatchLink> aniList(Map<String, dynamic> media) {
    final result = <Uri, WatchLink>{};
    final sites = media['externalLinks'];
    if (sites is List) {
      for (final e in sites.whereType<Map>()) {
        if (e['type'] != 'STREAMING') continue;
        final link = parse(e['url']);
        if (link != null) result[link.uri] = link;
      }
    }
    final eps = media['streamingEpisodes'];
    if (eps is List) {
      for (final e in eps.whereType<Map>()) {
        final m = RegExp(
          r'^Episode\s+(\d{1,5})(?:\s|$)',
          caseSensitive: false,
        ).firstMatch('${e['title']}');
        if (m == null) continue;
        final link = parse(e['url'], episode: int.parse(m[1]!));
        if (link != null) result[link.uri] = link;
      }
    }
    return result.values.toList();
  }
}
