import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers/app_providers.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/empty_state.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
import '../catalog/data/airing_info.dart';
import '../catalog/widgets/cover_image.dart';
import 'weekly_updates.dart';

class WeeklyButton extends ConsumerWidget {
  const WeeklyButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(unreadCountProvider);
    return TextButton.icon(
      onPressed: () =>
          context.push(count > 0 ? '/weekly?view=pending' : '/weekly'),
      icon: Badge.count(
        count: count,
        isLabelVisible: count > 0,
        child: const Icon(Icons.calendar_month_outlined),
      ),
      label: Text(count > 0 ? '追番更新' : '新番周表'),
    );
  }
}

enum _Filter {
  all,
  collected,
  followed,
  pending,
  recent,
  ended,
  upcoming,
  paused,
  uncertain,
}

class WeeklyPage extends ConsumerStatefulWidget {
  const WeeklyPage({super.key, this.view});
  final String? view;
  @override
  ConsumerState<WeeklyPage> createState() => _WeeklyPageState();
}

class _WeeklyPageState extends ConsumerState<WeeklyPage> {
  int? _selected;
  late _Filter _filter = _Filter.values.firstWhere(
    (f) => f.name == widget.view,
    orElse: () => _Filter.all,
  );

  Future<void> _read(Map<String, CatchUp> entries) async {
    final dao = ref.read(settingsDaoProvider);
    try {
      await Future.wait([
        for (final e in entries.entries)
          if (e.value.unread) markRead(dao, e.key, e.value.released.last),
      ]);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未能保存已读状态，请重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final schedule = ref.watch(weeklyProvider);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/library'),
        ),
        title: const Text('新番周表'),
        actions: [
          IconButton(
            tooltip: '刷新周表和分集',
            onPressed: schedule.isLoading
                ? null
                : () => ref.invalidate(weeklyProvider),
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppSizes.maxContentWidth,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
              child: schedule.when(
                skipLoadingOnRefresh: false,
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => Center(
                  child: SingleChildScrollView(
                    child: EmptyState(
                      icon: Icons.cloud_off_outlined,
                      title: '暂时无法获取周表',
                      description: '检查网络后重试，追番和播放历史仍在本机。',
                      action: FilledButton.tonal(
                        onPressed: () => ref.invalidate(weeklyProvider),
                        child: const Text('重新加载'),
                      ),
                    ),
                  ),
                ),
                data: (week) => _content(context, week),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, WeekSnapshot week) {
    final scheme = Theme.of(context).colorScheme;
    final today = shanghaiTime(DateTime.now());
    final day = _selected ?? today.weekday;
    final favorites = ref.watch(scheduledFavoritesProvider);
    final updates = ref.watch(updatesProvider);
    final unread = updates.shows.values.where((e) => e.unread).length;
    bool followed(AnimeSummary show) =>
        favorites.containsKey(show.id) ||
        (show.airingCatalogId != null &&
            favorites.containsKey(show.airingCatalogId));
    bool hasPending(AnimeSummary show) =>
        updates.shows[show.id]?.pending.isNotEmpty ?? false;
    final backlog = _filter == _Filter.pending;
    final calendar =
        _filter == _Filter.all ||
        _filter == _Filter.followed ||
        _filter == _Filter.collected;
    final active = week.items.where((s) => s.scheduled);
    final collected = active.where((s) => s.source == CatalogSource.cycani);
    final catalog = switch (_filter) {
      _Filter.followed => active.where(followed),
      _Filter.collected => collected,
      _ => active,
    };
    final pending =
        trackingItems(week.items, favorites).where(hasPending).toList()
          ..sort((a, b) {
            final first = updates.shows[a.id]!.unread;
            final second = updates.shows[b.id]!.unread;
            return first == second
                ? a.title.compareTo(b.title)
                : first
                ? -1
                : 1;
          });
    List<AnimeSummary> group(AiringState state) =>
        week.items.where((s) => s.airing?.state == state).toList();
    final ended = group(AiringState.ended)
      ..sort(
        (a, b) => (b.airing?.ended?.millisecondsSinceEpoch ?? 0).compareTo(
          a.airing?.ended?.millisecondsSinceEpoch ?? 0,
        ),
      );
    final recent = ended
        .where((s) => s.airing!.recent(DateTime.now()))
        .toList();
    final soon = group(AiringState.upcoming)
      ..sort(
        (a, b) => (a.airing?.start?.millisecondsSinceEpoch ?? 0).compareTo(
          b.airing?.start?.millisecondsSinceEpoch ?? 0,
        ),
      );
    final paused = group(AiringState.paused);
    final unsure = group(AiringState.uncertain);
    final items = switch (_filter) {
      _Filter.all ||
      _Filter.collected ||
      _Filter.followed => onDay(catalog, day),
      _Filter.pending => pending,
      _Filter.recent => recent,
      _Filter.ended => ended,
      _Filter.upcoming => soon,
      _Filter.paused => paused,
      _Filter.uncertain => unsure,
    };
    final metadataOnly =
        week.items.isNotEmpty &&
        week.items.every((s) => s.source == CatalogSource.anilist);
    final hint = switch (_filter) {
      _Filter.pending => '我的在看 · 观看达到 90% 算看完，已读只清除提醒',
      _Filter.recent => '最近 14 天完结 · 按放送结束日期排序',
      _Filter.ended => '本站完结作品及最近 14 天完结的资料条目',
      _Filter.upcoming => '未来 90 天 · AniList 预计开播日期，可在详情加入想看',
      _Filter.paused => '暂停播出或距离下次放送还有两周以上',
      _Filter.uncertain => '资料不足或匹配存在歧义，暂不计入连载排期',
      _ => '${dayNames[day - 1]}排期 · 按下次放送日期排序，时间为北京时间',
    };
    final fetched = shanghaiTime(week.fetched);
    final stamp =
        '${fetched.month}/${fetched.day} ${fetched.hour.toString().padLeft(2, "0")}:${fetched.minute.toString().padLeft(2, "0")}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final mode in _Filter.values)
              ChoiceChip(
                showCheckmark: false,
                label: Text(switch (mode) {
                  _Filter.all => '连载 ${active.length}',
                  _Filter.collected => '本站收录 ${collected.length}',
                  _Filter.recent => '近期完结 ${recent.length}',
                  _Filter.ended => '已完结 ${ended.length}',
                  _Filter.upcoming => '即将开播 ${soon.length}',
                  _Filter.paused => '暂停 ${paused.length}',
                  _Filter.uncertain => '待核实 ${unsure.length}',
                  _Filter.followed => '只看追番',
                  _Filter.pending =>
                    updates.loading > 0 && updates.shows.isEmpty
                        ? '待追 · 核对中'
                        : '待追 ${pending.length}',
                }),
                onSelected: (_) => setState(() => _filter = mode),
                selected: _filter == mode,
              ),
            if (unread > 0)
              TextButton.icon(
                onPressed: () => _read(updates.shows),
                icon: const Icon(Icons.done_all_rounded, size: 16),
                label: Text('全部已读 · $unread'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (calendar)
          Row(
            children: [
              for (int d = 1; d <= 7; d++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Material(
                      color: d == day
                          ? scheme.primary
                          : scheme.surfaceContainer,
                      borderRadius: AppRadius.mdAll,
                      child: InkWell(
                        borderRadius: AppRadius.mdAll,
                        onTap: () => setState(() => _selected = d),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Column(
                            children: [
                              Text(
                                d == today.weekday ? '今天' : dayNames[d - 1],
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: d == day
                                      ? scheme.onPrimary
                                      : scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${catalog.where((s) => s.broadcastDay == d).length} 部',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: d == day
                                      ? scheme.onPrimary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            week.offline
                ? '离线周表 · $stamp 缓存，联网后刷新待追进度'
                : metadataOnly
                ? '仅显示番剧资料 · 本站收录暂未核实   /   $stamp 刷新'
                : '$hint   /   $stamp 刷新',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: week.offline ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
        ),
        if (updates.loading > 0) const LinearProgressIndicator(minHeight: 2),
        if (updates.unavailable > 0)
          Text(
            '${updates.unavailable} 部暂时无法确认分集，可稍后刷新',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    child: EmptyState(
                      compact: true,
                      icon: !backlog
                          ? Icons.calendar_today_rounded
                          : week.offline
                          ? Icons.cloud_off_outlined
                          : updates.loading > 0
                          ? Icons.hourglass_top_rounded
                          : Icons.task_alt_rounded,
                      title: backlog
                          ? week.offline
                                ? '联网后可检查更新'
                                : updates.loading > 0
                                ? '正在核对分集…'
                                : updates.unavailable > 0
                                ? '部分进度暂不可用'
                                : updates.shows.isEmpty
                                ? '还没有可核对分集的在看条目'
                                : '已追上本站收录进度'
                          : !calendar
                          ? '这个分类暂无条目'
                          : _filter == _Filter.collected
                          ? '这天暂无已匹配的收录'
                          : _filter == _Filter.all
                          ? '这天暂无排期'
                          : '这天没有追番安排',
                      description: !backlog
                          ? '可以切换筛选，或稍后刷新。'
                          : week.offline
                          ? '可切回全部查看缓存排期。'
                          : updates.loading > 0
                          ? '正在检查 ${updates.loading} 部在看的番剧。'
                          : updates.unavailable > 0
                          ? '请稍后刷新重试。'
                          : updates.shows.isEmpty
                          ? '将次元城的番剧加入「在看」，或在详情中手动匹配播放源。'
                          : '有新集上线时，首页和追番页会显示提醒。',
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, box) {
                    final columns = (box.maxWidth / 385).floor().clamp(1, 3);
                    return GridView.builder(
                      key: ValueKey((_filter, day)),
                      padding: const EdgeInsets.only(top: 4, bottom: 24),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisExtent: 154,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: items.length,
                      itemBuilder: (_, i) {
                        final show = items[i];
                        final update = updates.shows[show.id];
                        return _ShowTile(
                          show: show,
                          progress: update,
                          followed: followed(show),
                          onRead: () => _read({show.id: ?update}),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _ShowTile extends StatelessWidget {
  const _ShowTile({
    required this.show,
    required this.progress,
    required this.followed,
    required this.onRead,
  });
  final AnimeSummary show;
  final CatchUp? progress;
  final bool followed;
  final VoidCallback onRead;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final data = progress;
    final day = show.broadcastDay;
    final time = airTime(show);
    final airing = show.airing;
    final heading = airing != null && (!show.scheduled || airing.time != null)
        ? airing.label
        : day == null
        ? '我的在看'
        : '${dayNames[day - 1]}  ${time ?? "时间待定"}';
    final site = data?.released.last ?? show.siteEpisode;
    final total = airing?.total ?? show.totalEpisodes;
    final subtitle = [
      if (data != null) '可播放',
      if (site != null) '本站第 $site 集',
      if (site == null && airing != null) show.availability,
      if (data != null)
        data.pending.isEmpty ? '已追平' : '待追 ${data.pending.length} 集',
      if (data == null && (total ?? 0) > 0) '共 $total 集',
    ].join(' · ');
    final next = data?.next;
    void detail() => context.push('/bangumi/${Uri.encodeComponent(show.id)}');
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: AppRadius.lgAll,
      child: InkWell(
        onTap: detail,
        borderRadius: AppRadius.lgAll,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              CoverImage(url: show.cover, width: 88, height: 130),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (data?.unread == true)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Badge(backgroundColor: colors.error),
                          ),
                        Expanded(
                          child: Tooltip(
                            message: airing?.evidence ?? '站点排期',
                            child: Text(
                              heading,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.primary,
                              ),
                            ),
                          ),
                        ),
                        if (followed)
                          Icon(
                            Icons.bookmark_rounded,
                            size: 17,
                            color: colors.primary,
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      show.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      subtitle.isEmpty ? '收录进度待确认' : subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(
                      height: 36,
                      child: Row(
                        children: [
                          Flexible(
                            child: TextButton.icon(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                alignment: Alignment.centerLeft,
                              ),
                              onPressed: next == null
                                  ? detail
                                  : () => context.push(
                                      '/watch/${Uri.encodeComponent(show.id)}/$next',
                                    ),
                              icon: Icon(
                                next == null
                                    ? Icons.arrow_forward_rounded
                                    : Icons.play_arrow_rounded,
                                size: 18,
                              ),
                              label: Text(
                                next != null
                                    ? '接着看第 $next 集'
                                    : show.source == CatalogSource.anilist
                                    ? '资料与追番'
                                    : '查看详情',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          if (data?.unread == true)
                            IconButton(
                              onPressed: onRead,
                              tooltip: '标为已读',
                              icon: const Icon(Icons.done_rounded, size: 18),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
