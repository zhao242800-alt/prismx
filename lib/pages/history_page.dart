import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons.dart';
import '../src/rust/core/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/prism_page_bar.dart';
import 'video_player_page.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final items = controller.historyTasks;
    final topInset = context.contentTopPadding;
    final bottomInset = NavigationDock.insetOf(context) + 16;

    return PrismScaffold(
      bar: PrismPageBar(
        title: Text(items.isEmpty ? '历史记录' : '历史记录 (${items.length})'),
      ),
      body: items.isEmpty
          ? Center(
              child: Padding(
                padding: EdgeInsets.fromLTRB(32, topInset, 32, bottomInset),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlyphIcon(
                      AppGlyphs.history,
                      size: 40,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '还没有已下载的内容',
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: cs.onSurface),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '完成的视频、GIF 和图片会保存在这里并同步到系统相册',
                      textAlign: TextAlign.center,
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            )
          : ListView.separated(
              padding: EdgeInsets.fromLTRB(16, topInset, 16, bottomInset),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) => _HistoryCard(
                task: items[index],
                controller: controller,
              ),
            ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.task, required this.controller});

  final DownloadTask task;
  final AppController controller;

  void _openItem(BuildContext context) {
    if (task.mediaKind == 'image') {
      controller.openMedia(task.filePath, task.mediaKind);
    } else {
      Navigator.of(context).push(
        CardPageRoute(
          builder: (_) => VideoPlayerPage(
            filePath: task.filePath,
            title: '@${task.author}',
            subtitle: task.fileName,
            thumbPath: task.localThumbPath,
            onOpenExternal: () =>
                controller.openMedia(task.filePath, task.mediaKind),
            onShare: () =>
                controller.shareMedia(task.filePath, task.mediaKind),
          ),
        ),
      );
    }
  }

  Future<void> _confirmDelete(BuildContext context) async {
    bool deleteLocal = true;
    await showFloatingDialog<void>(
      context: context,
      child: StatefulBuilder(
        builder: (ctx, setState) => Center(
          child: AlertDialog(
            title: '删除记录',
            destructive: true,
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  controller.deleteTaskRecord(task.id, deleteFile: deleteLocal);
                },
                child: const Text('删除'),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('确定移除 @${task.author} 的下载记录吗？'),
                const SizedBox(height: 12),
                ListRow(
                  padding: EdgeInsets.zero,
                  title: const Text('同时删除本地文件'),
                  trailing: Switch(
                    value: deleteLocal,
                    onChanged: (v) => setState(() => deleteLocal = v),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _thumbPlaceholder(ColorScheme cs, Glyph glyph) {
    return Container(
      color: cs.surfaceContainerHigh,
      child: Center(
        child: GlyphIcon(glyph, color: cs.onSurfaceVariant),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final hasLocalThumb = task.localThumbPath.isNotEmpty;
    final fallbackGlyph =
        task.mediaKind == 'image' ? AppGlyphs.image : AppGlyphs.video;
    final sizeStr = formatBytes(task.bytesTotal.toInt());
    final timeStr = formatTimeAgo(task.updatedAt);

    return Card(
      radius: 18,
      onPressed: () => _openItem(context),
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 76,
                  height: 76,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (hasLocalThumb)
                        Image.file(
                          File(task.localThumbPath),
                          fit: BoxFit.cover,
                          cacheWidth: 228,
                          cacheHeight: 228,
                          errorBuilder: (_, _, _) =>
                              _thumbPlaceholder(cs, fallbackGlyph),
                        )
                      else if (task.mediaKind == 'image' &&
                          task.filePath.isNotEmpty &&
                          !task.filePath.startsWith('content://'))
                        Image.file(
                          File(task.filePath),
                          fit: BoxFit.cover,
                          cacheWidth: 228,
                          cacheHeight: 228,
                          errorBuilder: (_, _, _) =>
                              _thumbPlaceholder(cs, AppGlyphs.image),
                        )
                      else
                        _thumbPlaceholder(cs, fallbackGlyph),
                      if (task.mediaKind != 'image')
                        Center(
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: const BoxDecoration(
                              color: Color(0x88000000),
                              shape: BoxShape.circle,
                            ),
                            child: const Center(
                              child: GlyphIcon(
                                AppGlyphs.play,
                                size: 14,
                                color: Color(0xFFFFFFFF),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '@${task.author}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.headline
                                .of(context)
                                .copyWith(color: cs.onSurface),
                          ),
                        ),
                        TonalChip(
                          label: mediaKindLabel(task.mediaKind),
                          color: cs.secondaryContainer,
                          foregroundColor: cs.onSecondaryContainer,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    if (task.textPreview.isNotEmpty)
                      Text(
                        task.textPreview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: cs.onSurfaceVariant),
                      )
                    else
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: cs.onSurfaceVariant),
                      ),
                    const SizedBox(height: 6),
                    Text(
                      '$sizeStr · $timeStr',
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                onPressed: () =>
                    controller.openMedia(task.filePath, task.mediaKind),
                icon: GlyphIcon(
                  AppGlyphs.folder,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
              ),
              IconButton(
                onPressed: () =>
                    controller.shareMedia(task.filePath, task.mediaKind),
                icon: GlyphIcon(
                  AppGlyphs.share,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
              ),
              IconButton(
                onPressed: () => controller.redownload(task),
                icon: GlyphIcon(
                  AppGlyphs.retry,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
              ),
              IconButton(
                onPressed: () => _confirmDelete(context),
                icon: GlyphIcon(
                  AppGlyphs.trash,
                  size: 18,
                  color: cs.error,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
