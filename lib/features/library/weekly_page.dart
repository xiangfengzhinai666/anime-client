import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers/app_providers.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/empty_state.dart';
import '../catalog/catalog_providers.dart';
import '../catalog/data/catalog_models.dart';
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

enum _Filter { all, followed, pending }

class WeeklyPage extends ConsumerStatefulWidget {
  const WeeklyPage({super.key, this.pending = false});
  final bool pending;
  @override
  ConsumerState<WeeklyPage> createState() => _WeeklyPageState();
}

class _WeeklyPageState extends ConsumerState<WeeklyPage> {
  int? _selected;
  late _Filter _filter = widget.pending ? _Filter.pending : _Filter.all;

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
    bool followed(AnimeSummary show) => favorites.containsKey(show.id);
    bool hasPending(AnimeSummary show) =>
        updates.shows[show.id]?.pending.isNotEmpty ?? false;
    final backlog = _filter == _Filter.pending;
    final catalog = week.items.where(
      (s) => _filter == _Filter.all || followed(s),
    );
    final items = backlog
        ? (week.items.where(hasPending).toList()..sort((a, b) {
            final first = updates.shows[a.id]!.unread;
            final second = updates.shows[b.id]!.unread;
            return first == second
                ? a.title.compareTo(b.title)
                : first
                ? -1
                : 1;
          }))
        : onDay(catalog, day);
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
                  _Filter.all => '全部 ${week.items.length}',
                  _Filter.followed => '只看追番',
                  _Filter.pending =>
                    updates.loading > 0 && updates.shows.isEmpty
                        ? '待追 · 核对中'
                        : '待追 ${week.items.where(hasPending).length}',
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
        if (!backlog)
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
                : backlog
                ? '本周在看 · 观看达到 90% 算看完，已读只清除提醒'
                : '${dayNames[day - 1]}排期 · 北京时间，以实际上线为准   /   $stamp 刷新',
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
                                ? '周表里还没有在看的番'
                                : '已追上本周连载'
                          : _filter == _Filter.all
                          ? '这天暂无排期'
                          : '这天没有追番安排',
                      description: !backlog
                          ? '试试其他日期或切换筛选。'
                          : week.offline
                          ? '可切回全部查看缓存排期。'
                          : updates.loading > 0
                          ? '正在检查 ${updates.loading} 部在看的番剧。'
                          : updates.unavailable > 0
                          ? '请稍后刷新重试。'
                          : updates.shows.isEmpty
                          ? '将周表里的番剧加入「在看」，就能在这里接着看。'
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
                          child: Text(
                            '${day == null ? "" : dayNames[day - 1]}  ${time ?? "时间待定"}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.primary,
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
                      data == null
                          ? (show.totalEpisodes == null ||
                                    show.totalEpisodes == 0
                                ? '暂无总集数'
                                : '共 ${show.totalEpisodes} 集')
                          : '更新至 ${data.released.last} 集 · ${next == null ? "已追平" : "待追 ${data.pending.length} 集"}',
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
                                next == null ? '查看详情' : '接着看第 $next 集',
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
