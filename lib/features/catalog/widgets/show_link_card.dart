import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers/app_providers.dart';
import '../../../app/theme/app_tokens.dart';
import '../../play/play_providers.dart';
import '../catalog_providers.dart';
import '../data/catalog_models.dart';
import '../data/show_links.dart';
import '../data/source_match.dart';
import 'cover_image.dart';

Future<bool> editShowLink(
  BuildContext context,
  AnimeDetail detail,
  CatalogSource target,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _LinkDialog(detail: detail, target: target),
    ) ??
    false;

Future<void> choosePlaySource(BuildContext context, AnimeDetail detail,
    List<CatalogSource> options) async {
  if (options.isEmpty) return;
  final selected = options.length == 1 ? options.first : await showDialog<CatalogSource>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: const Text('选择播放源'),
      children: [
        for (final option in options)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, option),
            child: Text(switch (option) {
              CatalogSource.acfun => 'AcFun · 免费集',
              CatalogSource.xdm => 'XDM · 第三方站点',
              CatalogSource.cycani => '次元城 · 需登录',
              _ => option.label,
            }),
          ),
      ],
    ),
  );
  if (context.mounted && selected != null) {
    await editShowLink(context, detail, selected);
  }
}

class ShowLinkCard extends ConsumerWidget {
  const ShowLinkCard({super.key, required this.detail, required this.target});
  final AnimeDetail detail;
  final CatalogSource target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = detail.summary;
    final registry = ref.watch(playbackSourcesProvider);
    final direct = registry.forSource(current.source) != null;
    final index = ref.watch(currentLinksProvider);
    final link = direct
        ? index.fromPlay(current.id, target)
        : index.fromCatalog(current.id);
    final other = direct ? link?.catalog : link?.play;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = link == null
        ? (direct
              ? (current.source.guestNative ? '可手动关联 B 站分集封面和弹幕' : '自动匹配 B 站的分集封面和弹幕')
              : current.source == CatalogSource.anilist
              ? '选择播放源，按实际收录分集播放'
              : '播放时自动寻找同名番剧')
        : '${link.catalog.source.label} 第 ${link.catalogEpisode} 集  ↔  ${link.play.source.label} 第 ${link.playEpisode} 集';

    Future<void> reset() async {
      if (link == null) return;
      try {
        await ref.read(showLinkStoreProvider).remove(link);
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已恢复自动匹配，原有追番和历史仍保留')));
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('未能解除匹配，请重试')));
        }
      }
    }

    final info = Row(
      children: [
        Icon(
          link == null ? Icons.auto_awesome_outlined : Icons.link_rounded,
          color: colors.primary,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                other == null
                    ? (direct ? '分集与弹幕' : '播放源')
                    : '${other.source.label} · ${other.title}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(text, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
    final buttons = Wrap(
      alignment: WrapAlignment.end,
      children: [
        if (link != null)
          TextButton(onPressed: reset, child: const Text('恢复自动')),
        FilledButton.tonalIcon(
          icon: const Icon(Icons.tune_rounded, size: 18),
          onPressed: () => direct
              ? editShowLink(context, detail, target)
              : choosePlaySource(context, detail, registry.adapters.map((a) => a.source).toList()),
          label: Text(link == null ? '手动匹配' : '更改匹配'),
        ),
      ],
    );
    return Container(
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.065),
        borderRadius: AppRadius.lgAll,
        border: Border.all(color: colors.primary.withValues(alpha: 0.18)),
      ),
      padding: AppSpacing.card,
      child: LayoutBuilder(
        builder: (_, constraints) => constraints.maxWidth >= 560
            ? Row(
                children: [
                  Expanded(child: info),
                  const SizedBox(width: AppSpacing.md),
                  buttons,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  info,
                  const SizedBox(height: AppSpacing.md),
                  buttons,
                ],
              ),
      ),
    );
  }
}

class _LinkDialog extends ConsumerStatefulWidget {
  const _LinkDialog({required this.detail, required this.target});
  final AnimeDetail detail;
  final CatalogSource target;

  @override
  ConsumerState<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends ConsumerState<_LinkDialog> {
  late final TextEditingController _query;
  List<AnimeSummary> _results = [];
  AnimeDetail? _selected;
  int _request = 0;
  bool _busy = false;
  String? _message;
  int _here = 1;
  int _there = 1;
  late final bool _direct;

  @override
  void initState() {
    super.initState();
    _direct =
        ref
            .read(playbackSourcesProvider)
            .forSource(widget.detail.summary.source) !=
        null;
    _query = TextEditingController(text: widget.detail.summary.title);
    _search();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final text = _query.text.trim();
    if (text.isEmpty) return;
    final ticket = ++_request;
    setState(() {
      _busy = true;
      _message = null;
      _results = [];
    });
    try {
      final source = ref
          .read(catalogAdaptersProvider)
          .firstWhere((s) => s.source == widget.target);
      final directId = RegExp(r'^#([0-9]+)$').firstMatch(text)?.group(1);
      final items = directId == null
          ? (await source.search(text, page: 1)).items
          : [(await source.detail(directId)).summary];
      if (!mounted || _request != ticket) return;
      final seen = <String>{};
      _results =
          items
              .where(
                (item) => item.source == widget.target && seen.add(item.id),
              )
              .toList()
            ..sort(
              (a, b) => matchScore(
                widget.detail.summary,
                b,
              ).compareTo(matchScore(widget.detail.summary, a)),
            );
      if (_results.isEmpty) _message = '没有找到条目，试试原名、简称或 #ID';
    } catch (_) {
      if (mounted && ticket == _request) _message = '搜索失败，请检查网络或调整关键词后重试';
    } finally {
      if (mounted && ticket == _request) setState(() => _busy = false);
    }
  }

  List<int> _numbers(AnimeDetail detail) {
    if (detail.summary.source == CatalogSource.anilist) {
      // 只用于对齐，集数未知时允许用户从第一集建立映射。
      final count = (detail.summary.totalEpisodes ?? 1).clamp(1, 10000);
      return List.generate(count, (i) => i + 1);
    }
    final ids =
        detail.episodes
            .where((e) => e.index > 0)
            .map((e) => e.index)
            .toSet()
            .toList()
          ..sort();
    return ids;
  }

  Future<void> _choose(AnimeSummary summary) async {
    final ticket = ++_request;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final detail = await ref
          .read(catalogRepositoryProvider)
          .detail(summary.id, force: true);
      if (!mounted || ticket != _request) return;
      final a = _numbers(widget.detail);
      final b = _numbers(detail);
      if (detail.summary.id != summary.id || a.isEmpty || b.isEmpty) {
        _message = '缺少可核对的分集，请选择其他条目';
        return;
      }
      final links = ref.read(currentLinksProvider);
      final existing = _direct
          ? links.fromPlay(widget.detail.summary.id, widget.target)
          : links.fromCatalog(widget.detail.summary.id);
      final same =
          existing != null &&
          (existing.catalog.id == summary.id || existing.play.id == summary.id);
      _here = same
          ? (_direct ? existing.playEpisode : existing.catalogEpisode)
          : a.first;
      _there = same
          ? (_direct ? existing.catalogEpisode : existing.playEpisode)
          : b.first;
      if (!a.contains(_here)) _here = a.first;
      if (!b.contains(_there)) _there = b.first;
      _selected = detail;
    } catch (_) {
      if (ticket == _request) _message = '分集读取失败，请稍后再试';
    } finally {
      if (mounted && ticket == _request) setState(() => _busy = false);
    }
  }

  ShowLink _binding(AnimeDetail other) => ShowLink(
    catalog: _direct ? other.summary : widget.detail.summary,
    play: _direct ? widget.detail.summary : other.summary,
    catalogEpisode: _direct ? _there : _here,
    playEpisode: _direct ? _here : _there,
  );

  Future<void> _save() async {
    final link = _binding(_selected!);
    final play = _direct ? widget.detail : _selected!;
    final ep = episodeByIndex(play.episodes, link.playEpisode);
    final adapter = ref
        .read(playbackSourcesProvider)
        .forSource(play.summary.source);
    if (ep == null || adapter == null || !adapter.canPlay(ep)) {
      setState(() => _message = '所选播放集没有可用地址，请重新选择');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(showLinkStoreProvider).save(link);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = '保存失败，请检查本机存储后重试';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final theme = Theme.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpacing.lg),
      child: SizedBox(
        width: 560,
        height: 560,
        child: Padding(
          padding: AppSpacing.card,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      selected == null ? '匹配${widget.target.label}条目' : '对齐分集',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: _busy && selected != null
                        ? null
                        : () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              if (selected == null) ...[
                Text(
                  '当前番剧 · ${widget.detail.summary.title}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: AppSpacing.lg),
                TextField(
                  controller: _query,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  decoration: InputDecoration(
                    hintText: '输入番名或 #ID',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: '搜索条目',
                      icon: const Icon(Icons.search_rounded),
                      onPressed: _search,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              if (_busy) const LinearProgressIndicator(),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  child: Text(
                    _message!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              if (selected == null)
                Expanded(
                  child: ListView.separated(
                    itemCount: _results.length,
                    separatorBuilder: (_, i) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final s = _results[i];
                      return ListTile(
                        enabled: !_busy,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: AppSpacing.xs,
                        ),
                        leading: CoverImage(
                          url: s.cover,
                          width: 40,
                          height: 54,
                          radius: AppRadius.sm,
                        ),
                        title: Text(
                          s.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            if (s.year != null) '${s.year}',
                            if (s.totalEpisodes != null) '${s.totalEpisodes} 话',
                            '#${s.sourceId}',
                          ].join('  ·  '),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => _choose(s),
                      );
                    },
                  ),
                )
              else ...[
                Expanded(child: _preview(selected)),
                const Divider(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _selected = null;
                              _message = null;
                            }),
                      child: const Text('重新选择'),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : _save,
                      child: const Text('保存匹配'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _preview(AnimeDetail other) {
    final link = _binding(other);
    final theme = Theme.of(context);
    final replaced = ref
        .watch(currentLinksProvider)
        .items
        .where(
          (e) =>
              e.overlaps(link) &&
              (e.catalog.id != link.catalog.id || e.play.id != link.play.id),
        );
    final targetNumbers = _numbers(other).toSet();
    final mapped = _numbers(widget.detail)
        .where((i) => targetNumbers.contains(i + _there - _here))
        .length;
    return ListView(
      children: [
        const Text('在两边各选一集内容相同的正片，其他集数会按相同差值对应。'),
        const SizedBox(height: AppSpacing.md),
        _anchor(widget.detail, _here, (i) => setState(() => _here = i)),
        const SizedBox(height: AppSpacing.sm),
        _anchor(other, _there, (i) => setState(() => _there = i)),
        const SizedBox(height: AppSpacing.md),
        Text('当前可对应 $mapped 集 · 缺集时不会借用其他集', style: theme.textTheme.bodySmall),
        if (!isReliableMatch(widget.detail.summary, other.summary))
          Text(
            '自动匹配置信度低，请核对季号和版本。',
            style: TextStyle(color: theme.colorScheme.error),
          ),
        for (final item in replaced)
          Text(
            '保存后将解除「${item.catalog.title}」与「${item.play.title}」的旧关联。',
            style: TextStyle(color: theme.colorScheme.error),
          ),
      ],
    );
  }

  Widget _anchor(AnimeDetail detail, int value, ValueChanged<int> onChanged) {
    final theme = Theme.of(context);
    final s = detail.summary;
    final titles = {for (final ep in detail.episodes) ep.index: ep.title};
    return Container(
      padding: AppSpacing.card,
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.06),
        borderRadius: AppRadius.mdAll,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${s.source.label} · ${s.title}',
            style: theme.textTheme.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            [if (s.year != null) '${s.year}', '#${s.sourceId}'].join(' · '),
            style: theme.textTheme.bodySmall,
          ),
          DropdownButton<int>(
            isExpanded: true,
            value: value,
            menuMaxHeight: 260,
            items: [
              for (final i in _numbers(detail))
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    titles[i] == null
                        ? '第 $i 集 · 对齐用'
                        : '第 $i 集  ·  ${titles[i]}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (i) {
                    if (i != null) onChanged(i);
                  },
          ),
        ],
      ),
    );
  }
}
