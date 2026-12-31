import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../play/data/media_libraries.dart';
import '../play/play_providers.dart';
import '../catalog/data/guest_catalog.dart';

class MediaSourcesPage extends ConsumerStatefulWidget {
  const MediaSourcesPage({super.key});
  @override
  ConsumerState<MediaSourcesPage> createState() => _SourcesState();
}

class _SourcesState extends ConsumerState<MediaSourcesPage> {
  final checks = <String, String>{};
  final timings = <String, int>{};
  bool saving = false;
  bool testing = false;

  Future<void> benchmark(List<MediaLibrary> items) async {
    setState(() {
      testing = true;
      timings.clear();
      checks.clear();
    });
    final queue = items.where((item) => item.enabled).iterator;
    Future<void> worker() async {
      while (mounted && queue.moveNext()) {
        await check(queue.current);
      }
    }

    try {
      await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> save(List<MediaLibrary> next) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await ref
          .read(settingsDaoProvider)
          .set(MediaLibrary.key, MediaLibrary.encode(next));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('播放源保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> check(MediaLibrary item) async {
    final key = item.name;
    setState(() {
      checks[key] = '检测中…';
      timings.remove(key);
    });
    final timer = Stopwatch()..start();
    String message;
    try {
      await LibraryReader()
          .list(item, item.root)
          .timeout(const Duration(seconds: 10));
      timings[key] = timer.elapsedMilliseconds;
      message = '目录可用 · ${timer.elapsedMilliseconds} ms';
    } on HttpException catch (e) {
      message = e.message.contains('401') || e.message.contains('403')
          ? '需要授权，请先挂载到 Windows'
          : '服务未返回可用目录';
    } catch (_) {
      message = '无法读取，请检查地址、权限和网络';
    }
    if (mounted) setState(() => checks[key] = message);
  }

  Future<void> add(List<MediaLibrary> items, LibraryKind kind) async {
    final folder = kind == LibraryKind.folder;
    final dir = folder ? await getDirectoryPath() : null;
    if (!mounted || (folder && dir == null)) return;
    final form = GlobalKey<FormState>();
    var name = '', root = dir ?? '';
    final item = await showDialog<MediaLibrary>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(folder ? '添加媒体文件夹' : '添加 WebDAV'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFormField(
                    autofocus: true,
                    initialValue: folder
                        ? Directory(dir!).uri.pathSegments
                              .where((s) => s.isNotEmpty)
                              .lastOrNull
                        : null,
                    decoration: const InputDecoration(labelText: '线路名称'),
                    maxLength: 24,
                    validator: (s) {
                      name = s!.trim();
                      return name.isEmpty ||
                              RegExp(r'[/?&#=\\]').hasMatch(name) ||
                              items.any((e) => e.name == name)
                          ? '请输入不重复的简单名称'
                          : null;
                    },
                  ),
                  if (folder)
                    Text(dir!)
                  else ...[
                    TextFormField(
                      decoration: const InputDecoration(
                        labelText: 'WebDAV 根目录',
                        hintText: 'https://nas.example/dav/anime/',
                      ),
                      validator: (s) {
                        try {
                          root = MediaLibrary.davRoot(s!).toString();
                        } catch (_) {
                          return '请填写不含账号、密码和参数的 HTTP(S) 目录地址';
                        }
                        return items.any((e) => e.root == root)
                            ? '该目录已添加'
                            : null;
                      },
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '仅添加可信的免登录直读目录。地址会保存在本机，请勿填写私密链接。需要认证时请先挂载为 Windows 驱动器，再选文件夹。',
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(ctx, MediaLibrary(kind, name, root));
              }
            },
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (!mounted || item == null) return;
    if (items.any((e) => e.root == item.root)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('该目录已添加')));
      return;
    }
    await save([...items, item]);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(mediaLibrariesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('播放源管理')),
      body: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: TextButton(
            onPressed: () => ref.invalidate(mediaLibrariesProvider),
            child: const Text('重新读取'),
          ),
        ),
        data: (items) => Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: AbsorbPointer(
              absorbing: saving || testing,
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('免登录优先'),
                    subtitle: const Text(
                      '综合搜索、详情和播放失败时，优先展示游客片单。浏览器打开，不改变下方客户端内的线路顺序。',
                    ),
                    value: ref.watch(guestFirstProvider).valueOrNull ?? true,
                    onChanged: (on) async {
                      try {
                        await ref
                            .read(settingsDaoProvider)
                            .set(guestFirstKey, on ? 'on' : 'off');
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('偏好保存失败，请重试')),
                          );
                        }
                      }
                    },
                  ),
                  const Divider(height: 28),
                  Text(
                    '客户端内播放顺序',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  const Text('从上到下尝试已启用的来源，播放失败时自动换线。检测目录响应时间，不能反映视频带宽或登录状态。'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        icon: const Icon(Icons.speed_rounded),
                        label: Text(testing ? '正在检测' : '检测已启用源'),
                        onPressed:
                            !items.any((e) => e.enabled) ||
                                checks.containsValue('检测中…')
                            ? null
                            : () => benchmark(items),
                      ),
                      if (!testing &&
                          items.where((e) => e.enabled).length > 1 &&
                          items
                              .where((e) => e.enabled)
                              .every((e) => checks.containsKey(e.name)) &&
                          !checks.containsValue('检测中…') &&
                          items.any(
                            (e) => e.enabled && timings.containsKey(e.name),
                          ))
                        FilledButton.tonalIcon(
                          icon: const Icon(Icons.sort_rounded),
                          label: const Text('按响应时间排序'),
                          onPressed: () => save(rankLibraries(items, timings)),
                        ),
                    ],
                  ),
                  if (testing) const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  for (final (index, item) in items.indexed)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text('${index + 1}  '),
                                Expanded(
                                  child: Text(
                                    item.name,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                ),
                                Switch(
                                  value: item.enabled,
                                  onChanged: (_) =>
                                      save([...items]..[index] = item.toggle()),
                                ),
                              ],
                            ),
                            Text(
                              item.root.isEmpty ? '内置在线源 · 需要次元城登录' : item.root,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (checks[item.name] != null)
                              Text(
                                checks[item.name]!,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            Wrap(
                              children: [
                                TextButton.icon(
                                  onPressed: checks[item.name] == '检测中…'
                                      ? null
                                      : () => check(item),
                                  icon: const Icon(Icons.speed),
                                  label: const Text('检测'),
                                ),
                                for (final delta in [-1, 1])
                                  IconButton(
                                    tooltip: delta < 0 ? '上移' : '下移',
                                    icon: Icon(
                                      delta < 0
                                          ? Icons.arrow_upward
                                          : Icons.arrow_downward,
                                    ),
                                    onPressed:
                                        index + delta < 0 ||
                                            index + delta >= items.length
                                        ? null
                                        : () => save(
                                            [...items]
                                              ..removeAt(index)
                                              ..insert(index + delta, item),
                                          ),
                                  ),
                                if (item.kind != LibraryKind.cycani)
                                  IconButton(
                                    tooltip: '移除配置，保留文件',
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: checks[item.name] == '检测中…'
                                        ? null
                                        : () {
                                            checks.remove(item.name);
                                            timings.remove(item.name);
                                            save([...items]..removeAt(index));
                                          },
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () => add(items, LibraryKind.folder),
                        icon: const Icon(Icons.folder_open),
                        label: const Text('添加文件夹'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => add(items, LibraryKind.webdav),
                        icon: const Icon(Icons.cloud_outlined),
                        label: const Text('添加 WebDAV'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Text(
                    '目录怎么放？',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '选择所有番剧的上级目录。每季单独建一个文件夹，以详情页完整片名或来源编号命名。\n例如  星海 第二季/01.mkv  或  anilist-123/EP02.mp4\n编号目录优先，重复集号会跳过。返回详情页即可选集。同一条目的不同线路共用观看进度。',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
