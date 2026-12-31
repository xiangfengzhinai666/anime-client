import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/guest_catalog.dart';

/// A platform page has its own episode numbering and watch state. Never infer
/// progress from navigation or let a late callback replace a newer session.
class GuestPlayer extends StatefulWidget {
  const GuestPlayer({
    super.key,
    required this.options,
    required this.index,
    required this.title,
    required this.openExternally,
  });
  final List<GuestOption> options;
  final int index;
  final String title;
  final void Function(GuestOption option) openExternally;

  @override
  State<GuestPlayer> createState() => _GuestPlayerState();
}

class _GuestPlayerState extends State<GuestPlayer> {
  static const channel = MethodChannel('anime_client/guest');
  late int index = widget.index;
  GuestOption get option => widget.options[index];
  int generation = 0;
  bool? loaded;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final request = ++generation;
    bool ok = false;
    try {
      ok =
          await channel
              .invokeMethod<bool>('open', option.link.uri.toString())
              .timeout(const Duration(seconds: 25)) ??
          false;
    } on Exception {
      // Missing/old runtime or timeout. Leave the browser choice to the user.
    }
    if (!mounted || generation != request) return;
    if (!ok) unawaited(_close());
    setState(() => loaded = ok);
  }

  Future<void> _close() async {
    try {
      await channel.invokeMethod<void>('close');
    } on Exception {
      // A missing plugin has no native surface to tear down.
    }
  }

  void _select(int value) {
    setState(() {
      index = value;
      loaded = null;
    });
    _open();
  }

  @override
  void dispose() {
    generation++;
    unawaited(_close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final next = (index + 1) % widget.options.length;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 56, // also reserved by GuestView::Resize
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              option.label,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          if (widget.options.length > 1)
            IconButton(
              tooltip: '换到 ${widget.options[next].label}',
              icon: const Icon(Icons.swap_horiz_rounded),
              onPressed: () => _select(next),
            ),
          IconButton(
            tooltip: '重新打开片单',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _select(index),
          ),
          IconButton(
            tooltip: '在浏览器打开',
            icon: const Icon(Icons.open_in_new_rounded),
            onPressed: () {
              final selected = option;
              Navigator.pop(context);
              widget.openExternally(selected);
            },
          ),
        ],
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: switch (loaded) {
            null => const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('正在打开官方选集页…'),
              ],
            ),
            false => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('无法打开内置播放器', style: TextStyle(fontSize: 18)),
                const SizedBox(height: 8),
                const Text(
                  '请检查网络和 Microsoft Edge WebView2 运行时，或点右上角用浏览器打开。',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    if (widget.options.length > 1)
                      FilledButton.icon(
                        icon: const Icon(Icons.swap_horiz_rounded),
                        onPressed: () => _select(next),
                        label: Text('试试 ${widget.options[next].label}'),
                      ),
                    OutlinedButton(
                      onPressed: () => _select(index),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ],
            ),
            true => const SizedBox.shrink(),
          },
        ),
      ),
    );
  }
}
