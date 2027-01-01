import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:xml/xml.dart';

import '../../catalog/data/catalog_models.dart';
import '../../catalog/data/cycani_catalog.dart';
import '../../danmaku/data/danmaku_models.dart';
import 'play_models.dart';

enum LibraryKind { cycani, folder, webdav }

class MediaLibrary {
  const MediaLibrary(this.kind, this.name, this.root, {this.enabled = true});
  static const builtin = MediaLibrary(LibraryKind.cycani, '次元城', '');
  static const key = 'play.libraries.v1';
  final LibraryKind kind;
  final String name, root;
  final bool enabled;
  MediaLibrary toggle() => MediaLibrary(kind, name, root, enabled: !enabled);
  static String encode(List<MediaLibrary> list) => jsonEncode([
    for (final l in list)
      {
        'type': l.kind.name,
        'name': l.name,
        'root': l.root,
        'enabled': l.enabled,
      },
  ]);
  static List<MediaLibrary> decode(String? raw) {
    if (raw == null) return [builtin];
    try {
      final result = <MediaLibrary>[];
      for (final e in jsonDecode(raw) as List) {
        final kind = LibraryKind.values.byName(e['type']);
        final l = MediaLibrary(
          kind,
          e['name'],
          e['root'],
          enabled: e['enabled'],
        );
        if (kind == LibraryKind.webdav) davRoot(l.root);
        if (kind == LibraryKind.folder && !path.isAbsolute(l.root)) continue;
        if (result.any(
          (s) => s.name == l.name || (kind == s.kind && l.root == s.root),
        )) {
          continue;
        }
        result.add(l);
      }
      if (!result.any((s) => s.kind == LibraryKind.cycani)) result.add(builtin);
      return result;
    } catch (_) {
      return [builtin];
    }
  }

  static Uri davRoot(String value) {
    final u = Uri.parse(value.trim());
    if (!['http', 'https'].contains(u.scheme) ||
        u.host.isEmpty ||
        u.userInfo.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment) {
      throw const FormatException('请填写不带密码和参数的 HTTP(S) 目录地址');
    }
    return u.path.endsWith('/')
        ? u
        : u.replace(pathSegments: [...u.pathSegments, '']);
  }
}

/// Move reachable sources first while keeping disabled slots and ties stable.
List<MediaLibrary> rankLibraries(
  List<MediaLibrary> items,
  Map<String, int> timings,
) {
  final sorted = items.indexed.where((pair) => pair.$2.enabled).toList()
    ..sort((a, b) {
      final first = timings[a.$2.name] ?? 0x7fffffff;
      final second = timings[b.$2.name] ?? 0x7fffffff;
      return first == second ? a.$1.compareTo(b.$1) : first.compareTo(second);
    });
  var index = 0;
  return [for (final item in items) item.enabled ? sorted[index++].$2 : item];
}

typedef MediaEntry = ({String name, String location, bool directory});

class LibraryReader {
  Future<List<MediaEntry>> list(MediaLibrary library, String directory) async {
    if (library.kind == LibraryKind.folder) {
      final result = <MediaEntry>[];
      await for (final f in Directory(directory).list(followLinks: false)) {
        if (f is! File && f is! Directory) continue;
        result.add((
          name: path.basename(f.path),
          location: f.path,
          directory: f is Directory,
        ));
        if (result.length > 10000) throw const FormatException('目录过大');
      }
      return result;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      return await (() async {
        final site = library.kind == LibraryKind.cycani;
        final base = site
            ? Uri.parse('${CycaniCatalog.base}/api/index/weekday')
            : MediaLibrary.davRoot(directory);
        final req = await client.openUrl(site ? 'GET' : 'PROPFIND', base);
        req.followRedirects = false;
        if (site) {
          CycaniCatalog.appHeaders.forEach((k, v) => req.headers.set(k, v));
        } else {
          req.headers.set('Depth', '1');
          req.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          req.write(
            '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>',
          );
        }
        final res = await req.close();
        if (res.statusCode != (site ? 200 : 207)) {
          throw HttpException('HTTP ${res.statusCode}');
        }
        final data = <int>[];
        await for (final chunk in res) {
          if (data.length + chunk.length > 4194304) {
            throw const FormatException('目录过大');
          }
          data.addAll(chunk);
        }
        final body = utf8.decode(data);
        if (!site) return parseDav(base, body);
        if (jsonDecode(body)['data']?['list'] is! List) {
          throw const FormatException();
        }
        return <MediaEntry>[];
      })().timeout(const Duration(seconds: 8));
    } finally {
      client.close(force: true);
    }
  }

  static List<MediaEntry> parseDav(Uri base, String xml) {
    if (xml.contains('<!DOCTYPE')) throw const FormatException('不支持 DTD');
    final doc = XmlDocument.parse(xml);
    if (doc.rootElement.name.local != 'multistatus') {
      throw const FormatException('不是 WebDAV 目录');
    }
    final result = <MediaEntry>[];
    for (final node in doc.rootElement.childElements.where(
      (e) => e.name.local == 'response',
    )) {
      final href = node.childElements
          .where((e) => e.name.local == 'href')
          .firstOrNull
          ?.innerText
          .trim();
      if (href == null || href.isEmpty) continue;
      final uri = base.resolve(href);
      if (!uri.hasAuthority ||
          uri.scheme != base.scheme ||
          uri.host != base.host ||
          uri.port != base.port ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          !uri.path.startsWith(base.path)) {
        continue;
      }
      final parts = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (parts.length !=
          base.pathSegments.where((s) => s.isNotEmpty).length + 1) {
        continue;
      }
      final name = parts.last;
      if (name.contains('/') ||
          name.contains('\\') ||
          name == '..' ||
          name == '.') {
        continue;
      }
      final folder =
          uri.path.endsWith('/') ||
          node.descendants.whereType<XmlElement>().any(
            (e) => e.name.local == 'collection',
          );
      result.add((name: name, location: uri.toString(), directory: folder));
    }
    return result;
  }

  Future<Map<int, String>> match(MediaLibrary lib, AnimeDetail detail) async {
    final dirs = (await list(lib, lib.root)).where((e) => e.directory);
    final summary = detail.summary;
    final id = summary.id.replaceFirst(':', '-');
    final names = {summary.title.trim(), detail.originalTitle.trim()}
      ..remove('');
    final byId = dirs.where((d) => d.name == id);
    final candidates =
        (byId.isNotEmpty ? byId : dirs.where((d) => names.contains(d.name)))
            .toList();
    if (candidates.length != 1) return {};
    final entries = await list(lib, candidates.single.location);
    final found = <int, String>{};
    final duplicates = <int>{};
    for (final entry in entries) {
      if (entry.directory) continue;
      final m = RegExp(
        r'^(?:EP|第)?\s*(\d{1,5})\s*(?:集|话)?\.(mp4|mkv|webm|m4v|mov|avi|ts)$',
        caseSensitive: false,
      ).firstMatch(entry.name);
      if (m == null) continue;
      final n = int.parse(m[1]!);
      if (n < 1 ||
          ((summary.totalEpisodes ?? 0) > 0 && n > summary.totalEpisodes!)) {
        continue;
      }
      if (found.containsKey(n)) duplicates.add(n);
      found[n] = entry.location;
    }
    for (final n in duplicates) {
      found.remove(n);
    }
    return found;
  }
}

class MediaPlan {
  MediaPlan(this.matches);
  final Map<MediaLibrary, Map<int, String>> matches;
  static Future<MediaPlan> load(
    List<MediaLibrary> sources,
    AnimeDetail detail, {
    LibraryReader? reader,
  }) async {
    // 独立游客源不受次元城登录和启用状态影响，保留用户媒体库作为备选。
    if (detail.summary.source.guestNative) {
      sources = [MediaLibrary.builtin, ...sources.where((l) => l.kind != LibraryKind.cycani)];
    }
    final results = await Future.wait([
      for (final l in sources)
        if (l.enabled)
          (() async {
            try {
              if (l.kind != LibraryKind.cycani) {
                return MapEntry(
                  l,
                  await (reader ?? LibraryReader())
                      .match(l, detail)
                      .timeout(const Duration(seconds: 10)),
                );
              }
            } catch (_) {}
            return MapEntry(l, <int, String>{});
          })(),
    ]);
    return MediaPlan(Map.fromEntries(results));
  }

  bool get builtinEnabled =>
      matches.keys.any((source) => source.kind == LibraryKind.cycani);

  Set<int> get numbers => matches.values.expand((m) => m.keys).toSet();
  List<AnimeEpisode> merge(List<AnimeEpisode> original) {
    if (!builtinEnabled) {
      final available = numbers;
      original = original.where((ep) => available.contains(ep.index)).toList();
    }
    if (numbers.isEmpty) return original;
    final ids = original.map((e) => e.index).toSet();
    return [
      ...original,
      for (final n in numbers)
        if (!ids.contains(n)) AnimeEpisode(index: n, title: '第 $n 集'),
    ]..sort((a, b) => a.index.compareTo(b.index));
  }

  Future<List<PlayLine>> lines(
    int number,
    Future<List<PlayLine>> Function()? builtin,
  ) async {
    final result = <PlayLine>[];
    Object? error;
    for (final entry in matches.entries) {
      if (entry.key.kind == LibraryKind.cycani) {
        if (builtin == null) continue;
        try {
          final request = builtin();
          result.addAll(
            await (numbers.contains(number)
                ? request.timeout(const Duration(seconds: 5))
                : request),
          );
        } catch (e) {
          error = e;
        }
      } else {
        final uri = entry.value[number];
        if (uri != null) {
          result.add(
            PlayLine(
              name: entry.key.name,
              url: uri,
              danmaku: const {DanmakuSource.bilibili},
            ),
          );
        }
      }
    }
    if (result.isEmpty) {
      if (error != null) throw error;
      throw StateError('没有启用且匹配本集的播放源，请在设置中检查播放源和目录');
    }
    return result;
  }
}
