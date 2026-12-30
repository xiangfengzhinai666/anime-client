import 'dart:io';

import 'package:anime_client/features/catalog/data/catalog_models.dart';
import 'package:anime_client/features/play/data/media_libraries.dart';
import 'package:anime_client/features/play/data/play_models.dart';
import 'package:anime_client/features/play/data/line_session.dart';
import 'package:flutter_test/flutter_test.dart';

const detail = AnimeDetail(
  summary: AnimeSummary(
    source: CatalogSource.cycani,
    sourceId: '123',
    title: '星海 第二季',
    totalEpisodes: 12,
  ),
);
const dav = MediaLibrary(
  LibraryKind.webdav,
  'NAS',
  'https://example.org/media/',
);
const site = MediaLibrary.builtin;
String xml(List<String> hrefs) =>
    '<d:multistatus xmlns:d="DAV:">${hrefs.map((h) => "<d:response><d:href>$h</d:href></d:response>").join()}</d:multistatus>';
void main() {
  test('只允许普通目录地址，拒绝密码、查询字符串和非 HTTP 协议', () {
    for (final url in [
      'ftp://example.org/',
      'https://u:p@example.org/',
      'https://example.org/?key=1',
      'https://example.org/#a',
    ]) {
      expect(() => MediaLibrary.davRoot(url), throwsFormatException);
    }
    expect(
      MediaLibrary.davRoot('https://example.org/media').toString(),
      dav.root,
    );
  });
  test('目录列表拒绝跨站、上级、非直接子项和本地 URI', () {
    final result = LibraryReader.parseDav(
      Uri.parse(dav.root),
      xml([
        '/media/',
        '../01.mp4',
        '/media/one/01.mp4',
        'https://other.example/media/01.mp4',
        'file:///media/01.mp4',
        '/media/02.mp4',
        '/media/a%2Fb.mp4',
      ]),
    );
    expect(result.single.name, '02.mp4');
  });
  test('真实文件夹优先编号，重名分集和超出范围的集数跳过', () async {
    final root = await Directory.systemTemp.createTemp('anime-src-test-');
    final idDir = await Directory('${root.path}/cycani-123').create();
    final titleDir = await Directory('${root.path}/星海 第二季').create();
    final files = [
      File('${titleDir.path}/05.mp4'),
      for (final name in [
        '01.mp4',
        'EP02.mkv',
        '第2集.mov',
        '第3集.webm',
        '13.mp4',
        '04.txt',
      ])
        File('${idDir.path}/$name'),
    ];
    addTearDown(() async {
      for (final f in files) {
        if (await f.exists()) await f.delete();
      }
      await titleDir.delete();
      await idDir.delete();
      await root.delete();
    });
    for (final f in files) {
      await f.create();
    }
    final library = MediaLibrary(LibraryKind.folder, '本机', root.path);
    final plan = await MediaPlan.load([library, site.toggle()], detail);
    expect(plan.numbers, {1, 3});
    const original = AnimeEpisode(index: 1, title: '原集名', sectionId: 'abc');
    expect(plan.merge([original]).first, original);
    expect(
      (await plan.lines(1, () async => throw Exception())).single.url,
      files[1].uri.toFilePath(),
    );
    expect(plan.lines(2, null), throwsStateError);
  });
  test('本机 WebDAV 实测 PROPFIND、中文目录、GET ', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final root = 'http://127.0.0.1:${server.port}/files/';
    final folder = '/files/${Uri.encodeComponent('星海 第二季')}/';
    final requests = <String>[];
    server.listen((req) async {
      requests.add(req.method);
      await req.drain<void>();
      if (req.method == 'PROPFIND') {
        expect(req.headers.value('Depth'), '1');
        expect(req.headers.value('Authorization'), isNull);
        req.response.statusCode = 207;
        req.response.write(
          xml(req.uri.path == '/files/' ? [folder] : ['${folder}EP01.mp4']),
        );
      } else {
        req.response.add([1, 2, 3]);
      }
      await req.response.close();
    });
    final lib = MediaLibrary(LibraryKind.webdav, '家庭库', root);
    final plan = await MediaPlan.load([lib, site], detail);
    expect(plan.numbers, {1});
    final lines = await plan.lines(1, () async => throw StateError('未登录'));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(Uri.parse(lines.single.url));
    expect(await (await request.close()).expand((c) => c).toList(), [1, 2, 3]);
    expect(requests, ['PROPFIND', 'PROPFIND', 'GET']);
  });
  test('排序、源禁用持久化，内置登录失败不影响另一个源', () async {
    final config = MediaLibrary.decode(
      MediaLibrary.encode([dav, site.toggle()]),
    );
    expect(config.first.name, 'NAS');
    expect(config.last.enabled, isFalse);
    final plan = MediaPlan({
      dav: {1: 'https://example.org/media/01.mp4'},
      site: {},
    });
    final lines = await plan.lines(
      1,
      () async => [
        const PlayLine(name: '在线', url: 'https://example.org/1.mp4'),
      ],
    );
    final session = LineSession(lines);
    expect(session.next(), 0);
    session.fail(0, '失败');
    expect(session.next(), 1);
    expect(session.next(), isNull);
    expect(
      (await plan.lines(1, () async => throw StateError('未登录'))).single.name,
      'NAS',
    );
    expect(
      plan.lines(3, () async => throw StateError('未登录')),
      throwsStateError,
    );
  });
}
