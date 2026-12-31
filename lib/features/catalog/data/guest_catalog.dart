import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers/app_providers.dart';
import 'catalog_models.dart';
import 'watch_link.dart';

const guestFirstKey = 'play.guestFirst';
final guestFirstProvider = StreamProvider<bool>(
  (ref) => ref
      .watch(settingsDaoProvider)
      .watch(guestFirstKey)
      .map((v) => v != 'off'),
);
final guestCatalogProvider = FutureProvider<GuestCatalog>(
  (ref) async =>
      GuestCatalog.parse(await rootBundle.loadString('assets/guest.json')),
);

class GuestOption {
  const GuestOption(this.label, this.link);
  final String label;
  final WatchLink link;

  static GuestOption? fromId(String site, String id) {
    const labels = {
      'ani_one': 'Ani-One 中文',
      'ani_one_asia': 'Ani-One Asia',
      'muse_hk': '木棉花 · 香港',
      'muse_tw': '木棉花 · 台湾',
      'abema': 'ABEMA · 日本',
    };
    final label = labels[site];
    if (label == null) return null;
    final abema = site == 'abema';
    if (!(abema ? RegExp(r'^\d+-\d+$') : RegExp(r'^PL[A-Za-z0-9_-]{32}$'))
        .hasMatch(id)) {
      return null;
    }
    final link = WatchLink.parse(
      abema
          ? 'https://abema.tv/video/title/$id'
          : 'https://www.youtube.com/playlist?list=$id',
    );
    return link == null ? null : GuestOption(label, link);
  }
}

class GuestShow {
  GuestShow(this.id, this.year, this.title, this.names, this.options);
  final String id;
  final int year;
  final String title;
  final Set<String> names;
  final List<GuestOption> options;
}

class GuestCatalog {
  GuestCatalog._(this.shows);
  final List<GuestShow> shows;

  static GuestCatalog parse(String raw) {
    final shows = <GuestShow>[];
    for (final item in (jsonDecode(raw) as List).whereType<Map>()) {
      final names = (item['names'] as List).whereType<String>().where(
        (v) => v.isNotEmpty,
      );
      final keys = names.map(TitleMatcher.normalize).toSet()..remove('');
      final id = item['id'];
      final year = DateTime.tryParse(item['start'])?.year;
      final options = <GuestOption>[];
      for (final link in (item['links'] as Map).entries) {
        final opt = GuestOption.fromId(link.key, link.value);
        if (opt != null) options.add(opt);
      }
      if (keys.isEmpty ||
          year == null ||
          options.isEmpty ||
          id is! String ||
          !RegExp(r'^[1-9]\d*$').hasMatch(id)) {
        continue;
      }
      shows.add(GuestShow('anilist:$id', year, names.first, keys, options));
    }
    return GuestCatalog._(shows);
  }

  List<GuestShow> search(String text) {
    final key = TitleMatcher.normalize(text.trim());
    if (key.isEmpty) return text.trim().isEmpty ? shows : const [];
    final exact = <GuestShow>[], rest = <GuestShow>[];
    for (final show in shows) {
      if (show.names.contains(key)) {
        exact.add(show);
      } else if (show.names.any((n) => n.contains(key))) {
        rest.add(show);
      }
    }
    return [...exact, ...rest];
  }

  // Resolve a known AniList ID strictly. Never fall back to another season.
  GuestShow? match(AnimeSummary summary, {String? boundId}) {
    final id = summary.source == CatalogSource.anilist
        ? summary.id
        : boundId ?? summary.airingCatalogId;
    if (id != null) return shows.where((show) => show.id == id).firstOrNull;
    if (summary.year == null) return null;
    final key = TitleMatcher.normalize(summary.title);
    final found = shows.where(
      (s) => s.year == summary.year && s.names.contains(key),
    );
    return found.length == 1 ? found.first : null;
  }
}

GuestShow? guestMatch(WidgetRef ref, AnimeSummary summary) {
  if (ref.watch(guestFirstProvider).valueOrNull == false) return null;
  final catalog = ref.watch(guestCatalogProvider).valueOrNull;
  if (catalog == null) return null;
  final binding = summary.source == CatalogSource.cycani
      ? ref
            .watch(currentLinksProvider)
            .fromPlay(summary.id, CatalogSource.anilist)
      : null;
  return catalog.match(summary, boundId: binding?.catalog.id);
}
