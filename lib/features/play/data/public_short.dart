import '../../catalog/data/catalog_models.dart';
import 'play_models.dart';

/// Fixed, reviewed Commons records. Routing accepts only enum IDs, never URLs.
enum PublicShort {
  olympics(
    '动物奥林匹克大会',
    '動物オリムピック大会',
    1928,
    '13:12',
    '3/36/The_Animal_Olympics_%281928%29.webm',
  ),
  train(
    '太郎的火车',
    '太郎さんの汽車',
    1929,
    '15:26',
    '8/83/Tar%C3%B4-san_no_kisha_%281929%29.webm',
  ),
  oldMan(
    '摘瘤爷爷',
    '瘤取り爺さん',
    1929,
    '10:25',
    '3/32/Kobu-tori_Jiisan_%281929%29.webm',
  );

  const PublicShort(
    this.title,
    this.original,
    this.year,
    this.runtime,
    this.path,
  );
  final String title;
  final String original;
  final int year;
  final String runtime;
  final String path;

  static PublicShort? byId(String? id) =>
      values.where((film) => film.name == id).firstOrNull;

  static List<PublicShort> search(String text) {
    if (text.trim().isEmpty) return values;
    final key = TitleMatcher.normalize(text);
    if (key.isEmpty) return const [];
    return values
        .where(
          (film) => [
            film.title,
            film.original,
            '经典短片',
            '村田安司',
            '${film.year}',
            Uri.decodeComponent(film.path.split('/').last.split('.').first)
                .replaceAll('_', ' '),
          ].any((s) => TitleMatcher.normalize(s).contains(key)),
        )
        .toList();
  }

  List<PlayLine> get lines {
    const root = 'https://upload.wikimedia.org/wikipedia/commons';
    final file = path.split('/').last;
    return [
      PlayLine(name: '原片 · 360p', url: '$root/$path', danmaku: const {}),
      PlayLine(
        name: '流畅 · 240p',
        url: '$root/transcoded/$path/$file.240p.vp9.webm',
        danmaku: const {},
      ),
    ];
  }
}
