import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:win32/win32.dart' as win;

import '../../../app/providers/app_providers.dart';
import '../catalog_providers.dart';
import '../data/catalog_models.dart';
import '../data/guest_catalog.dart';
import '../data/watch_link.dart';
import 'guest_player.dart';

final openWatchLinkProvider = Provider<bool Function(WatchLink)>(
  (ref) => (link) {
    if (!Platform.isWindows || WatchLink.parse(link.uri.toString()) == null) {
      return false;
    }
    return using((arena) {
      final file = link.uri.toString().toNativeUtf16(allocator: arena);
      final verb = 'open'.toNativeUtf16(allocator: arena);
      return win.ShellExecute(
            null,
            win.PCWSTR(verb),
            win.PCWSTR(file),
            null,
            null,
            win.SW_SHOWNORMAL,
          ).address >
          32;
    });
  },
);

class WatchPlatforms extends ConsumerWidget {
  const WatchPlatforms({super.key, required this.detail});
  final AnimeDetail detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden =
        guestMatch(
          ref,
          detail.summary,
        )?.options.map((o) => o.link.uri).toSet() ??
        const <Uri>{};
    final groups = <String, List<WatchLink>>{};
    void collect(AnimeDetail data) {
      for (final link in data.watchLinks) {
        if (hidden.contains(link.uri)) continue;
        (groups[link.site] ??= []).add(link);
      }
    }

    collect(detail);
    if (detail.summary.source == CatalogSource.cycani) {
      final links = ref.watch(currentLinksProvider);
      for (final source in [CatalogSource.bili, CatalogSource.anilist]) {
        final id = links.fromPlay(detail.summary.id, source)?.catalog.id;
        if (id == null) continue;
        final data = ref.watch(animeDetailProvider(id)).asData?.value;
        if (data != null && data.summary.id == id) collect(data);
      }
    }
    if (groups.isEmpty) return const SizedBox.shrink();
    final ordered = groups.entries.toList();
    if (ref.watch(guestFirstProvider).valueOrNull != false) {
      int priority(String label) => switch (label) {
        'YouTube' || 'ABEMA' => 0,
        'B站' || 'Bilibili TV' => 1,
        _ => 2,
      };
      ordered.sort((a, b) => priority(a.key).compareTo(priority(b.key)));
    }
    bool internal(WatchLink link) =>
        Platform.isWindows &&
        const {
          'www.bilibili.com',
          'www.youtube.com',
          'abema.tv',
        }.contains(link.uri.host);
    void open(WatchLink link) {
      if (!internal(link)) {
        openWatchPage(context, ref, link);
        return;
      }
      final episode = link.episode;
      final label = episode == null ? link.site : '${link.site} · 第 $episode 集';
      openPlatform(context, ref, detail.summary.title, [
        GuestOption(label, link),
      ], 0);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('平台观看', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            '播放图标在客户端内打开，外链图标用浏览器。保留平台原集号与观看限制，网页进度不回写。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final entry in ordered)
                OutlinedButton.icon(
                  icon: Icon(
                    internal(entry.value.first)
                        ? Icons.play_arrow_rounded
                        : Icons.open_in_new_rounded,
                    size: 16,
                  ),
                  label: Text(entry.key),
                  onPressed: () {
                    final list = entry.value
                      ..sort(
                        (a, b) => (a.episode ?? 0).compareTo(b.episode ?? 0),
                      );
                    if (list.length == 1 && list.single.episode == null) {
                      open(list.single);
                      return;
                    }
                    showDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text('${entry.key} · 平台观看'),
                        content: SizedBox(
                          width: 480,
                          child: GridView.builder(
                            shrinkWrap: true,
                            itemCount: list.length,
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 154,
                                  mainAxisExtent: 48,
                                  crossAxisSpacing: 8,
                                  mainAxisSpacing: 8,
                                ),
                            itemBuilder: (_, index) {
                              final link = list[index];
                              return OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                ),
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  open(link);
                                },
                                child: Text(
                                  link.episode == null
                                      ? '整季页面'
                                      : '第 ${link.episode} 集',
                                ),
                              );
                            },
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('关闭'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

void openPlatform(
  BuildContext context,
  WidgetRef ref,
  String title,
  List<GuestOption> options,
  int index,
) {
  if (!Platform.isWindows) {
    openWatchPage(context, ref, options[index].link);
    return;
  }
  Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => GuestPlayer(
        title: title,
        options: options,
        index: index,
        openExternally: (selected) {
          if (context.mounted) {
            openWatchPage(context, ref, selected.link);
          }
        },
      ),
    ),
  );
}

void openWatchPage(BuildContext context, WidgetRef ref, WatchLink link) {
  try {
    if (ref.read(openWatchLinkProvider)(link)) return;
  } catch (_) {}
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: const Text('无法打开默认浏览器'),
      action: SnackBarAction(
        label: '复制链接',
        onPressed: () =>
            Clipboard.setData(ClipboardData(text: link.uri.toString())),
      ),
    ),
  );
}
