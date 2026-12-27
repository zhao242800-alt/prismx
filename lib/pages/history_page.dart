import 'dart:io';

import 'package:flutter/foundation.dart';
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
import 'video_player_page.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.controller,
    this.activeTab,
  });

  final AppController controller;
  final ValueListenable<int>? activeTab;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    widget.activeTab?.addListener(_handleTabChanged);
    widget.controller.historyListenable.addListener(_syncSelectionWithHistory);
  }

  @override
  void didUpdateWidget(HistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTab != widget.activeTab) {
      oldWidget.activeTab?.removeListener(_handleTabChanged);
      widget.activeTab?.addListener(_handleTabChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.historyListenable.removeListener(
        _syncSelectionWithHistory,
      );
      widget.controller.historyListenable.addListener(
        _syncSelectionWithHistory,
      );
    }
  }

  @override
  void dispose() {
    widget.activeTab?.removeListener(_handleTabChanged);
    widget.controller.historyListenable.removeListener(
      _syncSelectionWithHistory,
    );
    super.dispose();
  }

  void _syncSelectionWithHistory() {
    if (!mounted || (!_selectionMode && _selectedIds.isEmpty)) return;
    final items = widget.controller.historyTasks;
    final validIds = items.map((e) => e.id).toSet();
    final beforeLen = _selectedIds.length;
    _selectedIds.removeWhere((id) => !validIds.contains(id));
    final shouldExit = _selectionMode && items.isEmpty;
    if (_selectedIds.length != beforeLen || shouldExit) {
      setState(() {
        if (shouldExit) _selectionMode = false;
      });
    }
  }

  void _handleTabChanged() {
    if (widget.activeTab?.value != 1 && _selectionMode) {
      _exitSelection();
    }
  }

  void _enterSelection(String id) {
    HapticFeedback.mediumImpact();
    setState(() {
      _selectionMode = true;
      _selectedIds.add(id);
    });
  }

  void _toggleSelection(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selectedIds.remove(id)) {
        _selectedIds.add(id);
      }
    });
  }

  void _exitSelection() {
    if (!_selectionMode && _selectedIds.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelectAll(List<DownloadTask> items) {
    HapticFeedback.selectionClick();
    setState(() {
      final allIds = items.map((e) => e.id).toSet();
      if (_selectedIds.length == allIds.length && allIds.isNotEmpty) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(allIds);
      }
    });
  }

  Future<void> _confirmBatchDelete(BuildContext context) async {
    final ids = _selectedIds.toList();
    if (ids.isEmpty) return;
    bool deleteLocal = true;
    await showFloatingDialog<void>(
      context: context,
      child: StatefulBuilder(
        builder: (ctx, setDialogState) => Center(
          child: AlertDialog(
            title: '批量删除',
            destructive: true,
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _exitSelection();
                  widget.controller.deleteTaskRecords(
                    ids,
                    deleteFile: deleteLocal,
                  );
                },
                child: Text('删除 (${ids.length})'),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('确定移除已选中的 ${ids.length} 条下载记录吗？'),
                const SizedBox(height: 12),
                ListRow(
                  padding: EdgeInsets.zero,
                  title: const Text('同时删除本地文件'),
                  trailing: Switch(
                    value: deleteLocal,
                    onChanged: (v) => setDialogState(() => deleteLocal = v),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSortButton(AppController ctrl) {
    return ElasticPress(
      child: PopupAnchor(
        targetBuilder: (open) => PrismGlassIconButton(
          glyph: Glyphs.sort,
          elastic: false,
          onPressed: open,
        ),
        popupBuilder: (_) => PopupMenu(
        items: [
          PopupMenuItem(
            label: '按时间',
            checked: ctrl.historySortBy == HistorySortBy.time,
            onPressed: () => ctrl.setHistorySort(sortBy: HistorySortBy.time),
          ),
          PopupMenuItem(
            label: '按名称',
            checked: ctrl.historySortBy == HistorySortBy.name,
            onPressed: () => ctrl.setHistorySort(sortBy: HistorySortBy.name),
          ),
          PopupMenuItem(
            label: '按应用',
            checked: ctrl.historySortBy == HistorySortBy.platform,
            onPressed: () =>
                ctrl.setHistorySort(sortBy: HistorySortBy.platform),
          ),
          PopupMenuItem(
            label: '降序',
            section: const PopupMenuSection(),
            checked: !ctrl.historySortAscending,
            onPressed: () => ctrl.setHistorySort(ascending: false),
          ),
          PopupMenuItem(
            label: '升序',
            checked: ctrl.historySortAscending,
            onPressed: () => ctrl.setHistorySort(ascending: true),
          ),
        ],
      ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final ctrl = widget.controller;
    final items = ctrl.sortedHistoryTasks;

    final selectedCount = _selectedIds.length;
    final allSelected = items.isNotEmpty && selectedCount == items.length;
    final topInset = context.contentTopPadding;
    final bottomInset = NavigationDock.insetOf(context) + 16;

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _exitSelection();
        }
      },
      child: PrismScaffold(
        bar: _selectionMode
            ? PrismPageBar(
                transitionKey: 'history-select',
                leading: Center(
                  child: PrismGlassIconButton(
                    glyph: Glyphs.close,
                    onPressed: _exitSelection,
                  ),
                ),
                titleTextStyle: AppTextStyle.headline
                    .of(context, emphasized: true)
                    .copyWith(color: cs.onSurface),
                title: Text(
                  '已选 $selectedCount 项',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  PrismGlassGooGroup(
                    children: [
                      PrismGlassButton(
                        label: allSelected ? '全不选' : '全选',
                        tone: PrismGlassTone.regular,
                        compact: true,
                        onPressed: () => _toggleSelectAll(items),
                      ),
                      PrismGlassButton(
                        label: '删除',
                        tone: PrismGlassTone.destructive,
                        compact: true,
                        onPressed: selectedCount > 0
                            ? () => _confirmBatchDelete(context)
                            : null,
                      ),
                    ],
                  ),
                ],
              )
            : PrismPageBar(
                transitionKey: 'history-normal',
                title: Text(items.isEmpty ? '历史记录' : '历史记录 (${items.length})'),
                actions: [
                  if (items.isNotEmpty) _buildSortButton(ctrl),
                ],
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
                itemBuilder: (context, index) {
                  final task = items[index];
                  return _HistoryCard(
                    key: ValueKey(task.id),
                    task: task,
                    controller: ctrl,
                    selectionMode: _selectionMode,
                    selected: _selectedIds.contains(task.id),
                    onLongPress: () {
                      if (_selectionMode) {
                        _toggleSelection(task.id);
                      } else {
                        _enterSelection(task.id);
                      }
                    },
                    onToggleSelect: () => _toggleSelection(task.id),
                  );
                },
              ),
      ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({
    super.key,
    required this.task,
    required this.controller,
    required this.selectionMode,
    required this.selected,
    required this.onLongPress,
    required this.onToggleSelect,
  });

  final DownloadTask task;
  final AppController controller;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onLongPress;
  final VoidCallback onToggleSelect;

  static final _revealCurve = SpringCurve(dropletSpring, seconds: 0.34);

  void _openItem(BuildContext context) {
    if (selectionMode) {
      onToggleSelect();
      return;
    }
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
          ),
        ),
      );
    }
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
    final revealDuration = context.motionDuration(
      const Duration(milliseconds: 280),
    );
    final checkDuration = context.motionDuration(
      const Duration(milliseconds: 200),
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: onLongPress,
      child: AnimatedScale(
        scale: selected ? 0.985 : 1.0,
        duration: checkDuration,
        curve: Curves.easeOutCubic,
        child: Card(
          radius: 18,
          isSelected: selected,
          fill: selected ? cs.primaryContainer.withValues(alpha: 0.45) : null,
          onPressed: () => _openItem(context),
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(end: selectionMode ? 1.0 : 0.0),
                duration: revealDuration,
                curve: selectionMode ? _revealCurve : Curves.easeInCubic,
                builder: (context, rawT, child) {
                  final t = rawT.clamp(0.0, 1.0);
                  if (t <= 0.001 && !selectionMode) {
                    return const SizedBox.shrink();
                  }
                  return ClipRect(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: t,
                      child: Opacity(
                        opacity: t,
                        child: Transform.scale(
                          scale: 0.6 + 0.4 * rawT.clamp(0.0, 1.08),
                          child: child,
                        ),
                      ),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: SizedBox.square(
                    dimension: 24,
                    child: AnimatedSwitcher(
                      duration: checkDuration,
                      switchInCurve: Curves.easeOutBack,
                      switchOutCurve: Curves.easeIn,
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: ScaleTransition(scale: anim, child: child),
                      ),
                      child: selected
                          ? const SelectionBadge(
                              key: ValueKey('checked'),
                              size: 24,
                              glyph: Glyphs.check,
                            )
                          : DecoratedBox(
                              key: const ValueKey('unchecked'),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: cs.outlineVariant,
                                  width: 2,
                                ),
                              ),
                              child: const SizedBox.expand(),
                            ),
                    ),
                  ),
                ),
              ),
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
                          label:
                              '${platformShortTag(task.sourceUrl, task.tweetId)} · ${mediaKindLabel(task.mediaKind)}',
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
        ),
      ),
    );
  }
}
