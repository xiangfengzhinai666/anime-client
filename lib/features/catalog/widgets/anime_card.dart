import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_tokens.dart';
import '../catalog_providers.dart';
import '../data/catalog_models.dart';
import 'cover_image.dart';

/// 番剧卡片：封面 + 标题 + 一行元信息。列表/网格通用。
class AnimeCard extends ConsumerWidget {
  const AnimeCard({
    super.key,
    required this.anime,
    required this.onTap,
    this.showSource = false,
  });

  final AnimeSummary anime;
  final VoidCallback onTap;
  final bool showSource;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.mdAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              children: [
                AspectRatio(
                  aspectRatio: 3 / 4,
                  child: CoverImage(
                    url: anime.cover,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    radius: AppRadius.md,
                  ),
                ),
                if (anime.score != null)
                  Positioned(
                    right: 6,
                    top: 6,
                    child: _ScoreBadge(score: anime.score!),
                  ),
                if (showSource)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: AppRadius.smAll,
                      ),
                      child: Text(
                        anime.source.label,
                        style: const TextStyle(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              anime.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 2),
            Text(
              _meta(anime, _progress(ref)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 次元城的条目可以拿到"已更新集数"，显示「更新至 N 话」。
  int? _progress(WidgetRef ref) {
    if (anime.source != CatalogSource.cycani) return null;
    if (anime.siteEpisode != null) return anime.siteEpisode;
    return ref.watch(animeProgressProvider(anime.id)).valueOrNull;
  }

  static String _meta(AnimeSummary anime, int? progress) {
    if (progress != null && progress > 0) {
      final year = anime.year == null ? '' : '${anime.year} · ';
      return anime.airing==null ? '$year更新至 $progress 话' : '本站第 $progress 集';
    }
    if (anime.airing != null) return anime.availability;
    // status 里已经带集数（"全26话"/"更新至第8集"）时，不再重复显示总集数
    final statusHasEpisodes = anime.status.contains('话') || anime.status.endsWith('集');
    final parts = <String>[
      if (anime.year != null) '${anime.year}',
      if (!statusHasEpisodes && (anime.totalEpisodes ?? 0) > 0)
        '${anime.totalEpisodes} 话',
      if (anime.status.isNotEmpty) anime.status,
    ];
    return parts.isEmpty ? '暂无信息' : parts.join(' · ');
  }
}

class _ScoreBadge extends StatelessWidget {
  const _ScoreBadge({required this.score});

  final double score;

  @override
  Widget build(BuildContext context) {
    final color = score >= 8.5
        ? const Color(0xFFFFB454)
        : (score >= 7.0 ? const Color(0xFF7AD4A0) : const Color(0xFF9A9AA8));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: AppRadius.smAll,
      ),
      child: Text(
        score.toStringAsFixed(1),
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 自适应网格：按可用宽度决定列数。
class AnimeGrid extends StatelessWidget {
  const AnimeGrid({
    super.key,
    required this.items,
    required this.onTap,
    this.shrinkWrap = true,
    this.minTileWidth = 150,
    this.controller,
    this.showSource = false,
  });

  final List<AnimeSummary> items;
  final void Function(AnimeSummary anime) onTap;
  final bool shrinkWrap;
  final double minTileWidth;
  final ScrollController? controller;
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns =
            (constraints.maxWidth / minTileWidth).floor().clamp(2, 7);
        return GridView.builder(
          controller: controller,
          shrinkWrap: shrinkWrap,
          physics: shrinkWrap
              ? const NeverScrollableScrollPhysics()
              : const AlwaysScrollableScrollPhysics(),
          itemCount: items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: AppSpacing.md,
            mainAxisSpacing: AppSpacing.lg,
            childAspectRatio: 0.56,
          ),
          itemBuilder: (context, index) {
            final anime = items[index];
            return AnimeCard(
              anime: anime,
              showSource: showSource,
              onTap: () => onTap(anime),
            );
          },
        );
      },
    );
  }
}
