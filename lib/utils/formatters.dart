String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB'];
  double v = bytes.toDouble();
  int i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i == 0 ? '${v.toInt()} B' : '${v.toStringAsFixed(1)} ${units[i]}';
}

String formatSpeed(int bps) {
  if (bps <= 0) return '';
  return '${formatBytes(bps)}/s';
}

String formatDuration(Duration d) {
  final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (d.inHours > 0) {
    return '${d.inHours}:$mins:$secs';
  }
  return '$mins:$secs';
}

String formatTimeAgo(int millis) {
  if (millis <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(millis);
  final diff = DateTime.now().difference(dt);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  return '${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
}

String statusLabel(String status) => switch (status) {
  'queued' => '排队中',
  'parsing' => '解析中',
  'downloading' => '下载中',
  'paused' => '已暂停',
  'completed' => '已完成',
  'skipped' => '已存在',
  'failed' => '失败',
  'cancelled' => '已取消',
  _ => status,
};

String mediaKindLabel(String kind) => switch (kind) {
  'gif' => 'GIF',
  'image' => '图片',
  _ => '视频',
};
