import 'dart:async';

import 'play_models.dart';

/// 每次主动打开或手选线路建立一轮。播放中断也只尝试本轮剩余的线路。
class LineSession {
  LineSession(this.lines, {String? preferred, int? selected}) {
    final first =
        selected ??
        lines.indexWhere((l) => safeName(l) == preferred && preferred != null);
    if (first >= 0 && first < lines.length) _pending.add(first);
    _pending.addAll(Iterable.generate(lines.length));
  }

  final List<PlayLine> lines;
  final _pending = <int>{};
  final _errors = <int, String>{};

  // 不保存临时链接、查询参数或重名线路。
  String? safeName(PlayLine line) {
    final name = line.name.trim();
    if (name.isEmpty ||
        name.length > 80 ||
        RegExp(r'[/?&#=\\]').hasMatch(name)) {
      return null;
    }
    return lines.where((l) => l.name.trim() == name).length == 1 ? name : null;
  }

  int? next() {
    if (_pending.isEmpty) return null;
    final index = _pending.first;
    _pending.remove(index);
    return index;
  }

  String label(int index) => safeName(lines[index]) ?? '线路 ${index + 1}';
  void fail(int index, String reason) => _errors[index] = reason;
  String get report =>
      _errors.entries.map((e) => '${label(e.key)} · ${e.value}').join('\n');
}

/// mpv 的原始错误可能包含临时链接，只展示可操作的分类。
String lineError(Object e) {
  final text = e.toString().toLowerCase();
  if (text.contains('403') || text.contains('401')) return '访问被拒绝，请重新获取线路';
  if (text.contains('404') ||
      text.contains('not found') ||
      text.contains('no such file')) {
    return '视频不存在';
  }
  if (text.contains('timeout') || text.contains('timed out')) return '连接超时';
  if (text.contains('decode') || text.contains('codec')) return '视频解码失败';
  return '无法读取视频';
}

/// open 返回时可能还没画面。首帧、异步错误、超时和离开页面只有第一个生效。
class FrameProbe {
  final _result = Completer<String?>();
  void _finish(String? reason) {
    if (!_result.isCompleted) _result.complete(reason);
  }

  void cancel() => _finish('已取消');
  void fail(Object error) => _finish(lineError(error));

  Future<String?> run(
    Future<void> Function() openAndWait, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final timer = Timer(timeout, () => _finish('等待首帧超时'));
    try {
      unawaited(
        Future<void>.sync(openAndWait)
            .then((_) => _finish(null), onError: fail),
      );
      return await _result.future;
    } finally {
      timer.cancel();
    }
  }
}
