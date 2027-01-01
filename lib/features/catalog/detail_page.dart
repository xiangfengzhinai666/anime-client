import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers/app_providers.dart';
import '../../app/theme/app_tokens.dart';
import '../../core/storage/daos.dart';
import '../../app/widgets/empty_state.dart';
import '../../app/widgets/section_header.dart';
import 'catalog_providers.dart';
import 'data/catalog_models.dart';
import '../play/play_providers.dart';
import 'widgets/show_link_card.dart';
import 'widgets/watch_platforms.dart';
import 'widgets/guest_results.dart';
import 'data/guest_catalog.dart';
import 'widgets/cover_image.dart';
import 'widgets/episode_card_grid.dart';

/// 播放地址使用真实播放条目的 ID，因此从详情、历史和首页进入共享进度。
Future<void> _playResolved(
  BuildContext context,
  WidgetRef ref,
  AnimeDetail detail,
  int episode,
) async {
  final registry = ref.read(playbackSourcesProvider);
  final repo = ref.read(catalogRepositoryProvider);
  final store = ref.read(showLinkStoreProvider);
  final messenger = ScaffoldMessenger.of(context);
  final direct = registry.forSource(detail.summary.source) != null;
  if (direct) {
    context.push('/watch/${Uri.encodeComponent(detail.summary.id)}/$episode');
    return;
  }
  final route = ModalRoute.of(context);
  final notice = messenger.showSnackBar(
    const SnackBar(content: Text('正在匹配播放源…'), duration: Duration(seconds: 2)),
  );
  try {
    final links = await store.read();
    if (!context.mounted || route?.isCurrent == false) return;
    final address = await registry.resolve(
      detail: detail,
      episode: episode,
      links: links,
      lookup: (id) => repo.detail(id),
    );
    if (!context.mounted || route?.isCurrent == false) return;
    if (links.fromCatalog(detail.summary.id)?.destination !=
        (await store.read()).fromCatalog(detail.summary.id)?.destination) {
      return;
    }
    if (!context.mounted || route?.isCurrent == false) return;
    notice.close();
    if (address != null) {
      context.push(
        '/watch/${Uri.encodeComponent(address.id)}/${address.episode}',
      );
      return;
    }
    final manual = links.fromCatalog(detail.summary.id);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          manual == null ? '没有找到可靠的播放源，请手动匹配' : '已选条目没有对应集数，请检查分集匹配',
        ),
        action: registry.adapters.isEmpty
            ? null
            : SnackBarAction(
                label: '手动匹配',
                onPressed: () {
                  if (context.mounted) {
                    choosePlaySource(
                      context,
                      detail,
                      registry.adapters.map((a) => a.source).toList(),
                    );
                  }
                },
              ),
      ),
    );
  } catch (_) {
    if (!context.mounted) return;
    notice.close();
    messenger.showSnackBar(const SnackBar(content: Text('读取匹配失败，请检查网络或更改匹配')));
  }
}

class AnimeDetailPage extends ConsumerWidget {
  const AnimeDetailPage({super.key, required this.internalId});

  final String internalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(animeDetailProvider(internalId));
    final scheduled =
        internalId.startsWith('anilist:') && ref.exists(weeklyProvider)
        ? ref
              .watch(weeklyProvider)
              .asData
              ?.value
              .items
              .where((s) => s.id == internalId)
              .firstOrNull
        : null;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: Text(
          detail.maybeWhen(
            data: (d) => scheduled?.title ?? d.summary.title,
            orElse: () => '番剧详情',
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              final link = ref
                  .read(currentLinksProvider)
                  .fromCatalog(internalId);
              if (link != null) {
                ref.invalidate(animeDetailProvider(link.play.id));
              }
              ref.invalidate(mediaPlanProvider(internalId));
              ref.invalidate(animeDetailProvider(internalId));
              ref.invalidate(animeEnrichmentProvider(internalId));
            },
          ),
        ],
      ),
      body: detail.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => scheduled != null
            ? _DetailBody(
                detail: AnimeDetail(
                  summary: scheduled,
                  synopsis: '详细资料暂时无法获取。仍可使用周表中的信息追番。',
                ),
                internalId: internalId,
              )
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xl),
                    child: EmptyState(
                      icon: Icons.cloud_off_rounded,
                      title: '加载失败',
                      description: '$error',
                      action: FilledButton.tonal(
                        onPressed: () =>
                            ref.invalidate(animeDetailProvider(internalId)),
                        child: const Text('重试'),
                      ),
                    ),
                  ),
                ),
              ),
        data: (data) => _DetailBody(
          detail: scheduled == null || data.summary.id != scheduled.id
              ? data
              : AnimeDetail(
                  summary: AnimeSummary.fromJson({
                    ...data.summary.toJson(),
                    'title': scheduled.title,
                  }),
                  watchLinks: data.watchLinks,
                  episodes: data.episodes,
                  synopsis: data.synopsis,
                  originalTitle: data.originalTitle,
                  areas: data.areas,
                  characters: data.characters,
                  followerCount: data.followerCount,
                  fetchedAt: data.fetchedAt,
                ),
          internalId: internalId,
        ),
      ),
    );
  }
}

class _DetailBody extends ConsumerWidget {
  const _DetailBody({required this.detail, required this.internalId});

  final AnimeDetail detail;
  final String internalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final summary = detail.summary;
    final registry = ref.watch(playbackSourcesProvider);
    final direct = registry.forSource(summary.source) != null;
    final metadata = summary.source == CatalogSource.anilist;
    final preview =
        metadata && (summary.status == '未播出' || summary.status == '已取消');
    final guest = preview ? null : guestMatch(ref, summary);
    final link = ref.watch(currentLinksProvider).fromCatalog(summary.id);
    final attached = link == null || preview
        ? null
        : ref.watch(animeDetailProvider(link.play.id));
    final site = attached?.asData?.value;
    final baseEpisodes = metadata
        ? <AnimeEpisode>[
            if (link != null && site != null && site.summary.id == link.play.id)
              for (final ep in site.episodes)
                if (registry.forSource(site.summary.source)?.canPlay(ep) ==
                        true &&
                    link.toCatalog(ep.index) > 0 &&
                    ((summary.totalEpisodes ?? 0) <= 0 ||
                        link.toCatalog(ep.index) <= summary.totalEpisodes!))
                  AnimeEpisode(
                    index: link.toCatalog(ep.index),
                    title: ep.title,
                    cover: ep.cover,
                  ),
          ]
        : detail.episodes;
    final playbackId = link?.play.id ?? internalId;
    final media = preview ? null : ref.watch(mediaPlanProvider(playbackId));
    final plan = media?.asData?.value;
    final allowSite = plan?.builtinEnabled ?? true;
    final libraryEpisodes = <int, int>{
      for (final index in plan?.numbers ?? const <int>{})
        if ((link?.toCatalog(index) ?? index) > 0 &&
            ((summary.totalEpisodes ?? 0) <= 0 ||
                (link?.toCatalog(index) ?? index) <= summary.totalEpisodes!))
          (link?.toCatalog(index) ?? index): index,
    };
    final episodes = baseEpisodes
        .where((ep) => allowSite || libraryEpisodes.containsKey(ep.index))
        .toList();
    final known = episodes.map((ep) => ep.index).toSet();
    for (final n in libraryEpisodes.keys) {
      if (!known.contains(n)) {
        episodes.add(AnimeEpisode(index: n, title: '第 $n 集'));
      }
    }
    if (libraryEpisodes.isNotEmpty) {
      episodes.sort((a, b) => a.index.compareTo(b.index));
    }
    void play(int index) {
      final fileIndex = libraryEpisodes[index];
      if (fileIndex != null) {
        context.push('/watch/${Uri.encodeComponent(playbackId)}/$fileIndex');
      } else {
        _playResolved(context, ref, detail, index);
      }
    }

    final targets = direct
        ? [
            CatalogSource.bili,
            if (ref
                    .watch(currentLinksProvider)
                    .fromPlay(summary.id, CatalogSource.anilist) !=
                null)
              CatalogSource.anilist,
          ]
        : registry.adapters.take(1).map((a) => a.source).toList();

    return SingleChildScrollView(
      padding: AppSpacing.page,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Header(
                detail: detail,
                guest: guest,
                loginRequired:
                    summary.source == CatalogSource.cycani &&
                    episodes.isNotEmpty &&
                    !libraryEpisodes.containsKey(episodes.first.index) &&
                    ref.watch(cycaniSessionProvider) == null,
                favoriteButton: _FavoriteButton(detail: detail),
                firstEpisode: episodes.firstOrNull?.index,
                findSource:
                    allowSite &&
                    metadata &&
                    episodes.isEmpty &&
                    !preview &&
                    link == null &&
                    targets.isNotEmpty,
                onPlay: play,
              ),
              const SizedBox(height: AppSpacing.xl),
              if (!preview) WatchPlatforms(detail: detail),
              if (!preview && (metadata || episodes.isNotEmpty))
                for (final target in targets) ...[
                  ShowLinkCard(detail: detail, target: target),
                  const SizedBox(height: AppSpacing.lg),
                ],
              if (detail.synopsis.isNotEmpty) ...[
                const SectionHeader(title: '简介'),
                Text(detail.synopsis, style: theme.textTheme.bodyLarge),
                const SizedBox(height: AppSpacing.xl),
              ],
              if (summary.tags.isNotEmpty) ...[
                const SectionHeader(title: '标签'),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    for (final tag in summary.tags) Chip(label: Text(tag)),
                  ],
                ),
                const SizedBox(height: AppSpacing.xl),
              ],
              SectionHeader(
                title: '剧集',
                description: metadata
                    ? (episodes.isEmpty
                          ? '分集以上线收录为准'
                          : '可播放 ${episodes.length} 集')
                    : episodes.isEmpty
                    ? '该源没有提供分集'
                    : '共 ${episodes.length} 集',
              ),
              if (attached?.isLoading == true ||
                  (episodes.isEmpty && media?.isLoading == true))
                const LinearProgressIndicator()
              else if (episodes.isEmpty)
                EmptyState(
                  icon: Icons.playlist_remove_rounded,
                  title: preview
                      ? summary.status
                      : !allowSite
                      ? '未匹配到已启用的片源'
                      : attached?.hasError == true
                      ? '分集读取失败'
                      : metadata
                      ? '等待收录'
                      : '暂无分集信息',
                  description: preview
                      ? '可以先加入「想看」，开播后再查看收录。'
                      : !allowSite
                      ? '检查播放源是否启用，以及文件夹名称和集号。'
                      : metadata
                      ? '可以先追番，或手动匹配已收录的播放源。'
                      : '换个源或稍后重试',
                  compact: true,
                )
              else
                EpisodeCardGrid(
                  episodes: episodes,
                  meta:
                      ref
                          .watch(episodeMetaProvider(internalId))
                          .asData
                          ?.value ??
                      const {},
                  fallbackCover: detail.summary.cover,
                  // 只有"当前源缺播放地址、且没有别的路"才标注；能播/可自动找源不标
                  badgeFor: (ep) {
                    if (libraryEpisodes.containsKey(ep.index)) return '媒体库';
                    if (ep.sectionId.isNotEmpty) return null;
                    if (direct) {
                      return '缺地址';
                    }
                    return null;
                  },
                  onPlay: play,
                ),
              const SizedBox(height: AppSpacing.xl),
              _EnrichmentSection(internalId: internalId),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.detail,
    required this.onPlay,
    required this.guest,
    required this.loginRequired,
    required this.favoriteButton,
    required this.firstEpisode,
    required this.findSource,
  });

  final AnimeDetail detail;
  final void Function(int episode)? onPlay;
  final GuestShow? guest;
  final bool loginRequired;
  final Widget favoriteButton;
  final int? firstEpisode;
  final bool findSource;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final summary = detail.summary;
    final meta = <String>[
      if (summary.year != null) '${summary.year}',
      if (detail.areas.isNotEmpty) detail.areas.join('/'),
      if ((summary.totalEpisodes ?? 0) > 0) '${summary.totalEpisodes} 话',
      if (summary.status.isNotEmpty) summary.status,
      '来源 ${summary.source.label}',
      summary.id.replaceFirst(':', '-'),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CoverImage(
          url: summary.cover,
          width: 184,
          height: 246,
          radius: AppRadius.lg,
        ),
        const SizedBox(width: AppSpacing.xl),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(summary.title, style: theme.textTheme.displaySmall),
              if (detail.originalTitle.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(detail.originalTitle, style: theme.textTheme.bodySmall),
              ],
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (summary.score != null)
                    _Pill(
                      icon: Icons.star_rounded,
                      text: summary.score!.toStringAsFixed(1),
                      color: const Color(0xFFFFB454),
                    ),
                  Text(meta.join(' · '), style: theme.textTheme.bodySmall),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.lg,
                runSpacing: AppSpacing.xs,
                children: [
                  if ((detail.viewCount ?? 0) > 0)
                    _Stat(
                      icon: Icons.visibility_outlined,
                      value: detail.viewCount!,
                    ),
                  if ((detail.followerCount ?? 0) > 0)
                    _Stat(
                      icon: Icons.favorite_border_rounded,
                      value: detail.followerCount!,
                    ),
                  if ((detail.danmakuCount ?? 0) > 0)
                    _Stat(
                      icon: Icons.subtitles_outlined,
                      value: detail.danmakuCount!,
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              if (guest != null) ...[
                Text('免登录优先 · 候选片单', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(guestHint, style: theme.textTheme.bodySmall),
                const SizedBox(height: 8),
                GuestButtons(show: guest!),
                const SizedBox(height: 12),
              ],
              Wrap(
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.sm,
                children: [
                  if (loginRequired)
                    OutlinedButton.icon(
                      onPressed: () => onPlay?.call(firstEpisode ?? 1),
                      icon: const Icon(Icons.lock_outline_rounded, size: 16),
                      label: const Text('次元城 · 需登录'),
                    )
                  else if (findSource || firstEpisode != null)
                    FilledButton.icon(
                      onPressed: () => onPlay?.call(firstEpisode ?? 1),
                      icon: Icon(
                        findSource ? Icons.search : Icons.play_arrow_rounded,
                      ),
                      label: Text(
                        findSource ? '查找并播放第 1 集' : '从第 $firstEpisode 集开始',
                      ),
                    ),
                  favoriteButton,
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text, required this.color});

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: AppRadius.pillAll,
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, required this.value});

  final IconData icon;
  final int value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(_format(value), style: theme.textTheme.bodySmall),
      ],
    );
  }

  static String _format(int value) {
    if (value >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(1)} 亿';
    }
    if (value >= 10000) return '${(value / 10000).toStringAsFixed(1)} 万';
    return '$value';
  }
}

class _EnrichmentSection extends ConsumerWidget {
  const _EnrichmentSection({required this.internalId});

  final String internalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enrichment = ref.watch(animeEnrichmentProvider(internalId));
    final theme = Theme.of(context);

    return enrichment.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
      data: (extra) {
        if (extra == null) return const SizedBox.shrink();
        if (extra.characters.isEmpty && extra.synopsis.isEmpty) {
          return const SizedBox.shrink();
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'AniList 补充',
              description: extra.summary.score == null
                  ? ''
                  : '评分 ${extra.summary.score!.toStringAsFixed(1)}',
            ),
            if (extra.characters.isNotEmpty)
              SizedBox(
                height: 148,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: extra.characters.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(width: AppSpacing.md),
                  itemBuilder: (context, index) {
                    final c = extra.characters[index];
                    return SizedBox(
                      width: 92,
                      child: Column(
                        children: [
                          CoverImage(
                            url: c.image,
                            width: 72,
                            height: 72,
                            radius: 36,
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            c.name,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            if (extra.characters.isEmpty && extra.synopsis.isNotEmpty) ...[
              Text(extra.synopsis, style: theme.textTheme.bodyLarge),
            ],
          ],
        );
      },
    );
  }
}

/// 追番按钮：三态（想看 / 在看 / 看过），可取消。
class _FavoriteButton extends ConsumerWidget {
  const _FavoriteButton({required this.detail});

  final AnimeDetail detail;

  int? get _bangumiId => int.tryParse(detail.summary.sourceId);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = _bangumiId;
    if (id == null) {
      return const SizedBox.shrink();
    }
    final source = detail.summary.source.key;
    final status = ref.watch(favoriteStatusProvider((source: source, id: id)));

    // 预约后才收录时，保留原始追番身份。自动片名匹配不能替用户合并或删除收藏。
    if (status == null &&
        detail.summary.source == CatalogSource.cycani &&
        ref.exists(weeklyProvider)) {
      final catalogId = ref
          .watch(weeklyProvider)
          .asData
          ?.value
          .items
          .where((s) => s.id == detail.summary.id)
          .firstOrNull
          ?.airing
          ?.catalogId;
      if (catalogId != null &&
          ref.watch(
                favoriteStatusProvider((source: 'anilist', id: catalogId)),
              ) !=
              null) {
        return OutlinedButton.icon(
          onPressed: () => context.push(
            '/bangumi/${Uri.encodeComponent('anilist:$catalogId')}',
          ),
          icon: const Icon(Icons.bookmark_rounded),
          label: const Text('管理资料页追番'),
        );
      }
    }

    Future<void> setCategory(String value) async {
      final dao = ref.read(favoritesDaoProvider);
      if (status != null || value == '__remove__') {
        await dao.editGroup(
          ref.read(currentLinksProvider).members(detail.summary.id),
          value == '__remove__' ? null : FavoriteCategory.fromKey(value),
        );
      } else {
        await dao.upsert(
          bangumiId: id,
          title: detail.summary.title,
          cover: detail.summary.cover,
          category: FavoriteCategory.fromKey(value),
          totalEpisodes: detail.summary.totalEpisodes ?? 0,
          source: source,
        );
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            value == '__remove__'
                ? '已取消追番'
                : '已加入「${FavoriteCategory.fromKey(value).label}」',
          ),
        ),
      );
    }

    return PopupMenuButton<String>(
      tooltip: '追番',
      onSelected: setCategory,
      itemBuilder: (context) => [
        for (final category in FavoriteCategory.values)
          PopupMenuItem(
            value: category.key,
            child: Text(
              category == status ? '${category.label}（当前）' : category.label,
            ),
          ),
        if (status != null) const PopupMenuDivider(),
        if (status != null)
          const PopupMenuItem(value: '__remove__', child: Text('取消追番')),
      ],
      child: OutlinedButton.icon(
        // 点击交给外层 PopupMenuButton，这里只是外观；用主题色保证看起来可点
        onPressed: null,
        style: OutlinedButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.primary,
          disabledForegroundColor: Theme.of(context).colorScheme.primary,
          side: BorderSide(color: Theme.of(context).colorScheme.outline),
        ),
        icon: Icon(
          status == null ? Icons.bookmark_add_outlined : Icons.bookmark_rounded,
        ),
        label: Text(status == null ? '追番' : status.label),
      ),
    );
  }
}
