import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers/app_providers.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/empty_state.dart';
import '../../app/widgets/page_scaffold.dart';
import '../../app/widgets/section_header.dart';
import '../catalog/catalog_providers.dart';
import '../library/weekly_page.dart';
import '../library/weekly_updates.dart';
import '../catalog/data/airing_info.dart';
import '../catalog/widgets/cover_image.dart';
import '../catalog/data/catalog_merge.dart';
import '../catalog/data/catalog_models.dart';
import '../catalog/widgets/anime_card.dart';
import '../catalog/widgets/hero_carousel.dart';

/// 首页：轮播（高分老番）+ 当季新番（中文标题）+ 高分推荐 + 继续观看。
class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(recentHistoryProvider);
    final season = ref.watch(homeSeasonProvider);
    final classic = ref.watch(homeClassicProvider);
    final popular = ref.watch(homePopularProvider);
    final schedule = ref.watch(weeklyProvider).asData?.value;
    final all = schedule?.items ?? const <AnimeSummary>[];
    final today = airingToday(all, DateTime.now());
    final updates = ref.watch(updatesProvider);
    final pending = trackingItems(
      all,
      ref.watch(scheduledFavoritesProvider),
    ).where((e) => updates.shows[e.id]?.unread == true).toList();
    final recent =
        all.where((s) => s.airing?.recent(DateTime.now()) == true).toList()
          ..sort((a, b) => b.airing!.ended!.compareTo(a.airing!.ended!));
    final soon =
        all
            .where(
              (s) =>
                  s.airing?.state == AiringState.upcoming &&
                  s.airing?.start != null,
            )
            .toList()
          ..sort((a, b) => a.airing!.start!.compareTo(b.airing!.start!));

    void open(AnimeSummary anime) =>
        context.push('/bangumi/${Uri.encodeComponent(anime.id)}');

    return PageScaffold(
      title: '首页',
      subtitle: schedule?.offline == true ? '离线排期 · 联网后可刷新' : null,
      actions: [
        const WeeklyButton(),
        IconButton(
          tooltip: '刷新',
          onPressed: () {
            ref.invalidate(weeklyProvider);
            ref.invalidate(homePopularProvider);
            ref.invalidate(homeClassicProvider);
          },
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CarouselBlock(
            page: classic,
            onOpen: open,
            onRetry: () => ref.invalidate(homeClassicProvider),
          ),
          const SizedBox(height: AppSpacing.lg),
          const SectionHeader(title: '继续观看'),
          history.when(
            loading: () => const SizedBox.shrink(),
            error: (e, _) => EmptyState(
              icon: Icons.error_outline_rounded,
              title: '读取观看记录失败',
              description: '$e',
              compact: true,
            ),
            data: (items) {
              if (items.isEmpty) {
                return Text(
                  '开始观看后，可以在这里续播。',
                  style: Theme.of(context).textTheme.bodySmall,
                );
              }
              return LayoutBuilder(
                builder: (context, box) {
                  final columns = ((box.maxWidth + 12) / 312).floor().clamp(
                    1,
                    3,
                  );
                  final width = (box.maxWidth - (columns - 1) * 12) / columns;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      for (final item in items)
                        SizedBox(
                          width: width,
                          child: _HistoryRow(
                            title: item.title.isEmpty
                                ? '番剧 ${item.bangumiId}'
                                : item.title,
                            cover: item.cover,
                            episode: item.episode,
                            progress: item.durationSeconds == 0
                                ? 0
                                : item.positionSeconds / item.durationSeconds,
                            onTap: () {
                              final id = '${item.source}:${item.bangumiId}';
                              if (item.source == 'cycani') {
                                context.push(
                                  '/watch/${Uri.encodeComponent(id)}/${item.episode}',
                                );
                              } else {
                                context.push(
                                  '/bangumi/${Uri.encodeComponent(id)}',
                                );
                              }
                            },
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
          const SizedBox(height: AppSpacing.lg),
          if (schedule != null) ...[
            _HomeShelf(
              title: '今日排期',
              items: today,
              onOpen: open,
              path: '/weekly',
            ),
            if (pending.isNotEmpty)
              _HomeShelf(
                title: '我的追番更新',
                items: pending,
                onOpen: open,
                path: '/weekly?view=pending',
                updates: updates,
              ),
          ],
          SectionHeader(
            title: '当季新番',
            description: '连载中',
            trailing: TextButton(
              onPressed: () => context.push('/weekly'),
              child: const Text('查看全部'),
            ),
          ),
          _CatalogBlock(
            page: season,
            onRetry: () => ref.invalidate(weeklyProvider),
            onOpen: open,
          ),
          const SizedBox(height: AppSpacing.xl),
          SectionHeader(
            title: '热门番剧',
            trailing: TextButton(
              onPressed: () => context.go('/browse'),
              child: const Text('查看全部'),
            ),
          ),
          _CatalogBlock(
            page: popular,
            onOpen: open,
            onRetry: () => ref.invalidate(homePopularProvider),
          ),
          const SizedBox(height: AppSpacing.xl),
          if (recent.isNotEmpty)
            _HomeShelf(
              title: '近期完结',
              items: recent,
              onOpen: open,
              path: '/weekly?view=recent',
            ),
          if (soon.isNotEmpty)
            _HomeShelf(
              title: '即将开播',
              items: soon,
              onOpen: open,
              path: '/weekly?view=upcoming',
            ),
        ],
      ),
    );
  }
}

class _HomeShelf extends StatelessWidget {
  const _HomeShelf({
    required this.title,
    required this.items,
    required this.path,
    required this.onOpen,
    this.updates,
  });
  final String title;
  final List<AnimeSummary> items;
  final String path;
  final void Function(AnimeSummary) onOpen;
  final UpdateList? updates;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: title,
          trailing: TextButton(
            onPressed: () => context.push(path),
            child: const Text('查看全部'),
          ),
        ),
        if (items.isEmpty)
          Text('今天暂无已确认的放送安排', style: theme.textTheme.bodySmall)
        else
          LayoutBuilder(
            builder: (_, box) {
              final columns = (box.maxWidth / 290).floor().clamp(1, 4);
              final width = (box.maxWidth - (columns - 1) * 12) / columns;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final item in items.take(columns))
                    SizedBox(
                      width: width,
                      child: Material(
                        color: theme.colorScheme.surfaceContainerLow,
                        borderRadius: AppRadius.mdAll,
                        child: InkWell(
                          onTap: () => onOpen(item),
                          borderRadius: AppRadius.mdAll,
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              children: [
                                CoverImage(
                                  url: item.cover,
                                  width: 58,
                                  height: 80,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleSmall,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        updates != null
                                            ? '本站第 ${updates!.shows[item.id]!.released.last} 集 · 待追 ${updates!.shows[item.id]!.pending.length} 集'
                                            : item.airing == null
                                            ? item.status
                                            : item.source ==
                                                      CatalogSource.anilist &&
                                                  item.airing?.state !=
                                                      AiringState.upcoming
                                            ? '${item.availability} · ${item.airing!.label}'
                                            : item.airing!.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              color: theme.colorScheme.primary,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        const SizedBox(height: AppSpacing.xl),
      ],
    );
  }
}

/// 轮播区：加载中给骨架，失败给可重试的提示。
class _CarouselBlock extends StatelessWidget {
  const _CarouselBlock({
    required this.page,
    required this.onOpen,
    required this.onRetry,
  });

  final AsyncValue<CatalogPage> page;
  final void Function(AnimeSummary) onOpen;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final height = (box.maxWidth * .255).clamp(226.0, 310.0);
        return page.when(
          loading: () => Container(
            height: height,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: AppRadius.xlAll,
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
          error: (error, _) => EmptyState(
            icon: Icons.cloud_off_rounded,
            title: '推荐加载失败',
            description: '$error',
            compact: true,
            action: FilledButton.tonal(
              onPressed: onRetry,
              child: const Text('重试'),
            ),
          ),
          data: (data) {
            if (data.items.isEmpty) return const SizedBox.shrink();
            // 轮播只要"好看的老番"：排除超长篇（柯南/海贼）与低分作
            final pool = data.items.where((a) {
              final eps = a.totalEpisodes;
              final tooLong = eps != null && eps > 150;
              final lowScore = (a.score ?? 0) < 8.0;
              return !tooLong && !lowScore;
            }).toList();
            return HeroCarousel(
              height: height,
              onBrowse: () => context.go('/browse'),
              items: pool.length >= 3 ? pool : data.items,
              onOpen: onOpen,
            );
          },
        );
      },
    );
  }
}

/// 一个数据区块：加载骨架 / 错误重试 / 网格。
class _CatalogBlock extends StatelessWidget {
  const _CatalogBlock({
    required this.page,
    required this.onRetry,
    required this.onOpen,
  });

  final AsyncValue<CatalogPage> page;
  final VoidCallback onRetry;
  final void Function(AnimeSummary) onOpen;

  @override
  Widget build(BuildContext context) {
    return page.when(
      loading: () => const _SkeletonGrid(),
      error: (error, _) => EmptyState(
        icon: Icons.cloud_off_rounded,
        title: '数据加载失败',
        description: '$error',
        compact: true,
        action: FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
      ),
      data: (data) {
        if (data.items.isEmpty) {
          return const EmptyState(
            icon: Icons.inbox_outlined,
            title: '这里还没有内容',
            compact: true,
          );
        }
        // 同系列只留第一部（鬼灭 5 条连排太丑），再取两行
        final distinct = CatalogMerger.distinctSeries(data.items);
        return AnimeGrid(items: distinct.take(14).toList(), onTap: onOpen);
      },
    );
  }
}

class _SkeletonGrid extends StatelessWidget {
  const _SkeletonGrid();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth / 150).floor().clamp(2, 7);
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: columns,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: AppSpacing.md,
            mainAxisSpacing: AppSpacing.lg,
            childAspectRatio: 0.56,
          ),
          itemBuilder: (_, _) => DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: AppRadius.mdAll,
              border: Border.all(color: scheme.outlineVariant),
            ),
          ),
        );
      },
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.title,
    required this.cover,
    required this.episode,
    required this.progress,
    required this.onTap,
  });

  final String title;
  final String cover;
  final int episode;
  final double progress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: AppRadius.mdAll,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: AppRadius.mdAll,
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Row(
            children: [
              // 封面缩略图（和历史页一致）；没有封面就退回图标
              SizedBox(
                width: 96,
                height: 54,
                child: ClipRRect(
                  borderRadius: AppRadius.smAll,
                  child: cover.isEmpty
                      ? Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.movie_outlined,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      : CoverImage(url: cover, fit: BoxFit.cover, radius: 0),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '第 $episode 集 · ${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: AppRadius.pillAll,
                      child: LinearProgressIndicator(
                        value: progress.clamp(0.0, 1.0),
                        minHeight: 3,
                        backgroundColor:
                            theme.colorScheme.surfaceContainerHighest,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded),
            ],
          ),
        ),
      ),
    );
  }
}
