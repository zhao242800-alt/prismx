import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons.dart';
import '../src/rust/core/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/prism_glass_button.dart';
import '../widgets/prism_page_bar.dart';

class TasksPage extends StatefulWidget {
  const TasksPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  final _urlController = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _submit([String? overrideText]) async {
    if (_submitting) return;
    final text = overrideText ?? _urlController.text;
    setState(() => _submitting = true);
    final ok = await widget.controller.submitRawText(text);
    if (ok && overrideText == null) {
      _urlController.clear();
    }
    if (mounted) setState(() => _submitting = false);
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isNotEmpty) {
      _urlController.text = text;
      _urlController.selection = TextSelection.collapsed(offset: text.length);
      HapticFeedback.selectionClick();
    }
  }

  void _clearInput() {
    if (_urlController.text.isEmpty) return;
    HapticFeedback.selectionClick();
    _urlController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final ctrl = widget.controller;
    final tasks = ctrl.activeTasks;
    final hasClearable = tasks.any(
      (t) =>
          t.status == 'failed' ||
          t.status == 'cancelled' ||
          t.status == 'skipped',
    );
    final topInset = context.contentTopPadding;
    final bottomInset = NavigationDock.insetOf(context) + 16;

    return PrismScaffold(
      bar: PrismPageBar(
        title: const Text('PrismX'),
        actions: [
          if (hasClearable)
            PrismGlassButton(
              label: '清理',
              tone: PrismGlassTone.regular,
              compact: true,
              onPressed: ctrl.clearFinishedQueue,
            ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, topInset, 16, bottomInset),
        children: [
          // Large paste box with embedded fused Clear + Download glass buttons
          Card(
            radius: 22,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                      width: 1,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 14, 10, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _urlController,
                          minLines: 4,
                          maxLines: 6,
                          textInputAction: TextInputAction.done,
                          onTapOutside: (_) =>
                              FocusManager.instance.primaryFocus?.unfocus(),
                          style: AppTextStyle.body
                              .of(context)
                              .copyWith(color: cs.onSurface),
                          decoration: const InputDecoration.collapsed(
                            hintText: '粘贴 X / Instagram / 抖音链接，或完整分享口令…',
                            hintMaxLines: 2,
                          ),
                          onSubmitted: (_) => _submit(),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            PrismGlassIconButton(
                              glyph: Glyphs.paste,
                              size: TonalButtonSize.section,
                              iconSize: 17,
                              color: cs.primary,
                              absorbDrag: true,
                              onPressed: _pasteFromClipboard,
                            ),
                            const Spacer(),
                            ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _urlController,
                              builder: (_, value, _) {
                                final hasText = value.text.trim().isNotEmpty;
                                return PrismGlassGooGroup(
                                  children: [
                                    PrismGlassButton(
                                      label: '清除',
                                      tone: PrismGlassTone.regular,
                                      compact: true,
                                      onPressed: hasText && !_submitting
                                          ? _clearInput
                                          : null,
                                    ),
                                    PrismGlassButton(
                                      label: _submitting ? '解析中…' : '下载',
                                      tone: PrismGlassTone.primary,
                                      compact: true,
                                      onPressed:
                                          _submitting ? null : () => _submit(),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '支持 X / Instagram / 抖音视频与图片，也可通过系统分享直达',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),

          // Clipboard detection prompt
          if (ctrl.detectedClipboardUrl != null) ...[
            const SizedBox(height: 12),
            Card(
              fill: cs.primaryContainer,
              radius: 18,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      GlyphIcon(
                        Glyphs.paste,
                        size: 18,
                        color: cs.onPrimaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '检测到剪贴板中的 ${platformLabelFromUrl(ctrl.detectedClipboardUrl!)} 链接',
                          style: AppTextStyle.headline
                              .of(context)
                              .copyWith(color: cs.onPrimaryContainer),
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.dismissClipboardPrompt,
                        icon: GlyphIcon(
                          Glyphs.close,
                          size: 16,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    ctrl.detectedClipboardUrl!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: cs.onPrimaryContainer),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: PrismGlassButton(
                      label: _submitting ? '解析中…' : '一键下载',
                      tone: PrismGlassTone.primary,
                      compact: true,
                      onPressed: _submitting
                          ? null
                          : () => _submit(ctrl.detectedClipboardUrl),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              tasks.isEmpty ? '下载队列' : '下载队列 (${tasks.length})',
              style: AppTextStyle.subheadline
                  .of(context, emphasized: true)
                  .copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 8),

          if (tasks.isEmpty)
            Card(
              radius: 18,
              padding: const EdgeInsets.symmetric(vertical: 42, horizontal: 20),
              child: Column(
                children: [
                  GlyphIcon(
                    AppGlyphs.download,
                    size: 38,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '暂无进行中的任务',
                    style: AppTextStyle.headline
                        .of(context)
                        .copyWith(color: cs.onSurface),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '从 X、Instagram 或抖音分享链接到 PrismX，或直接粘贴在上方即可开始',
                    textAlign: TextAlign.center,
                    style: AppTextStyle.subheadline
                        .of(context)
                        .copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            )
          else
            for (final task in tasks) ...[
              _ActiveTaskCard(task: task, controller: ctrl),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

class _ActiveTaskCard extends StatelessWidget {
  const _ActiveTaskCard({required this.task, required this.controller});

  final DownloadTask task;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final isRunning =
        task.status == 'queued' ||
        task.status == 'parsing' ||
        task.status == 'downloading';
    final isPaused = task.status == 'paused';
    final isFailed = task.status == 'failed';
    final isCancelled = task.status == 'cancelled';
    final title = task.author.isNotEmpty ? '@${task.author}' : '正在识别链接…';
    final downloaded = task.bytesDownloaded.toInt();
    final total = task.bytesTotal.toInt();
    final speed = task.speedBps.toInt();

    return Card(
      radius: 18,
      isError: isFailed,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GlyphBadge(
                glyph: task.mediaKind == 'image'
                    ? AppGlyphs.image
                    : AppGlyphs.video,
                tone: isFailed ? GlyphTone.system : GlyphTone.data,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: cs.onSurface),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      task.fileName.isNotEmpty
                          ? task.fileName
                          : task.sourceUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TonalChip(
                label: statusLabel(task.status),
                color: isFailed ? cs.errorContainer : cs.primaryContainer,
                foregroundColor:
                    isFailed ? cs.onErrorContainer : cs.onPrimaryContainer,
              ),
            ],
          ),
          if (isRunning || isPaused) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: (isPaused || (task.status == 'downloading' && total > 0))
                  ? task.progress.clamp(0.0, 1.0)
                  : null,
              minHeight: 5,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                      total > 0
                          ? '${formatBytes(downloaded)} / ${formatBytes(total)} (${(task.progress * 100).round()}%)'
                          : isPaused
                          ? '已暂停 (${formatBytes(downloaded)})'
                          : task.status == 'downloading'
                          ? '正在下载… (${formatBytes(downloaded)})'
                          : task.status == 'parsing'
                          ? '正在调用多源接口解析…'
                          : '等待下载通道…',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: cs.onSurfaceVariant),
                ),
                const Spacer(),
                if (!isPaused && speed > 0)
                  Text(
                    formatSpeed(speed),
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .copyWith(color: cs.primary),
                  ),
              ],
            ),
          ],
          if (task.errorMessage.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              task.errorMessage,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: isFailed ? cs.error : cs.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (isRunning)
                PrismGlassGooGroup(
                  children: [
                    PrismGlassButton(
                      label: '取消',
                      tone: PrismGlassTone.regular,
                      compact: true,
                      onPressed: () => controller.cancel(task.id),
                    ),
                    PrismGlassButton(
                      label: '暂停',
                      tone: PrismGlassTone.primary,
                      compact: true,
                      onPressed: () => controller.pause(task.id),
                    ),
                  ],
                ),
              if (isPaused)
                PrismGlassGooGroup(
                  children: [
                    PrismGlassButton(
                      label: '取消',
                      tone: PrismGlassTone.regular,
                      compact: true,
                      onPressed: () => controller.cancel(task.id),
                    ),
                    PrismGlassButton(
                      label: '继续',
                      tone: PrismGlassTone.primary,
                      compact: true,
                      onPressed: () => controller.resume(task.id),
                    ),
                  ],
                ),
              if (isFailed || isCancelled)
                PrismGlassGooGroup(
                  children: [
                    PrismGlassButton(
                      label: '移除',
                      tone: PrismGlassTone.regular,
                      compact: true,
                      onPressed: () =>
                          controller.deleteTaskRecord(task.id, deleteFile: false),
                    ),
                    PrismGlassButton(
                      label: '重试',
                      tone: PrismGlassTone.primary,
                      compact: true,
                      onPressed: () => controller.retry(task.id),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}
