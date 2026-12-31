import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../play/data/public_short.dart';
import '../data/guest_catalog.dart';
import 'watch_platforms.dart';

const guestHint = '客户端内打开官方页面选集，可切换平台或用浏览器打开。地区、限免和会员限制仍适用，网页进度不回写。';

class GuestButtons extends ConsumerWidget {
  const GuestButtons({super.key, required this.show});
  final GuestShow show;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final (index, option) in show.options.indexed)
          Tooltip(
            message: '在客户端内打开 ${option.link.uri.host}',
            child: FilledButton.icon(
              style: index == 0
                  ? null
                  : FilledButton.styleFrom(
                      backgroundColor: Theme.of(context)
                          .colorScheme
                          .secondaryContainer,
                      foregroundColor: Theme.of(context)
                          .colorScheme
                          .onSecondaryContainer,
                    ),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              onPressed: () =>
                  openPlatform(context, ref, show.title, show.options, index),
              label: Text(option.label),
            ),
          ),
      ],
    );
  }
}

class GuestResults extends ConsumerStatefulWidget {
  const GuestResults({super.key, required this.keyword, this.only = false});
  final String keyword;
  final bool only;
  @override
  ConsumerState<GuestResults> createState() => _GuestResultsState();
}

class _GuestResultsState extends ConsumerState<GuestResults> {
  int limit = 12;
  @override
  Widget build(BuildContext context) {
    if (!widget.only && ref.watch(guestFirstProvider).valueOrNull == false) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final films = PublicShort.search(widget.keyword);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (films.isNotEmpty) ...[
          Text('经典短片 · 免登录点播', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            '村田安司作品 · Wikimedia Commons · 支持原片与流畅线路',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final film in films)
                FilledButton.tonalIcon(
                  onPressed: () => context.push('/short/${film.name}'),
                  icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                  label: Text(
                    '${film.title}  ·  ${film.year}  ·  ${film.runtime}',
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
        ],
        _platforms(ref, theme, films.isNotEmpty),
      ],
    );
  }

  Widget _platforms(WidgetRef ref, ThemeData theme, bool hasShorts) {
    final state = ref.watch(guestCatalogProvider);
    final catalog = state.valueOrNull;
    if (catalog == null) {
      if (!widget.only) return const SizedBox.shrink();
      if (state.hasError) {
        return TextButton(
          onPressed: () => ref.invalidate(guestCatalogProvider),
          child: const Text('重新读取游客片单'),
        );
      }
      return const LinearProgressIndicator();
    }
    final results = catalog.search(widget.keyword);
    if (results.isEmpty) {
      return widget.only && !hasShorts
          ? const Text('游客片单暂未收录这部作品，试试原名或综合搜索。')
          : const SizedBox.shrink();
    }
    final shown = widget.only ? limit : 2;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.only ? '游客片单 · ${results.length} 部' : '免登录优先 · 候选片单',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(guestHint, style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          for (final show in results.take(shown))
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final title = Text(
                      '${show.title}  ·  ${show.year}',
                      style: theme.textTheme.bodyLarge,
                    );
                    final buttons = GuestButtons(show: show);
                    if (box.maxWidth < 850) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [title, const SizedBox(height: 8), buttons],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: title),
                        const SizedBox(width: 12),
                        Flexible(flex: 2, child: buttons),
                      ],
                    );
                  },
                ),
              ),
            ),
          if (widget.only && results.length > limit)
            Center(
              child: TextButton(
                onPressed: () => setState(() => limit += 12),
                child: const Text('更多游客片单'),
              ),
            ),
          if (widget.only)
            Text(
              '片单索引来自 bangumi-data · CC BY 4.0',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}
