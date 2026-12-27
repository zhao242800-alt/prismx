import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons.dart';
import '../services/update_service.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/prism_page_bar.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.controller});

  final AppController controller;

  Future<void> _handleCheckUpdate(BuildContext context) async {
    final result = await controller.checkForUpdates();
    if (result == null || !result.hasUpdate || !context.mounted) return;
    await showFloatingDialog<void>(
      context: context,
      child: _UpdateDialog(controller: controller, result: result),
    );
  }

  Future<void> _editTextDialog(
    BuildContext context, {
    required String title,
    required String hint,
    required String initialValue,
    required ValueChanged<String> onSave,
    bool obscure = false,
  }) {
    return showFloatingDialog<void>(
      context: context,
      child: _TextEditDialog(
        title: title,
        hint: hint,
        initialValue: initialValue,
        obscure: obscure,
        onSave: onSave,
      ),
    );
  }

  Future<void> _selectStorageDialog(
    BuildContext context, {
    required String kind,
    required String title,
    required String currentTarget,
    required List<String> presets,
  }) async {
    final cs = context.colorScheme;
    final effective = currentTarget.isEmpty ? presets.first : currentTarget;
    await showFloatingDialog<void>(
      context: context,
      child: Center(
        child: AlertDialog(
          title: title,
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                controller.pickStorageDirectory(kind);
              },
              child: const Text('选择其他文件夹…'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ],
          child: Builder(
            builder: (ctx) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < presets.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  Card(
                    fill: const Color(0x00000000),
                    padding: EdgeInsets.zero,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      controller.setStorageTarget(kind, presets[i]);
                    },
                    child: ListRow(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      title: Text(presets[i]),
                      trailing: effective == presets[i]
                          ? Text(
                              '当前',
                              style: AppTextStyle.caption1
                                  .of(ctx, emphasized: true)
                                  .copyWith(color: cs.primary),
                            )
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final ctrl = controller;
    final s = ctrl.settings;
    final topInset = context.contentTopPadding;
    final bottomInset = NavigationDock.insetOf(context) + 16;

    return PrismScaffold(
      bar: const PrismPageBar(title: Text('设置')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, topInset, 16, bottomInset),
        children: [
          _SectionLabel('下载策略'),
          Card(
            radius: 18,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListRow(
                  leading: const GlyphBadge(
                    glyph: AppGlyphs.video,
                    tone: GlyphTone.data,
                  ),
                  title: const Text('默认画质'),
                  trailing: Text(switch (s.preferredQuality) {
                    '720p' => '720p',
                    '480p' => '480p',
                    _ => '最高',
                  }),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: SegmentedControl<String>(
                    segments: const [
                      ('best', '最高码率'),
                      ('720p', '720p'),
                      ('480p', '480p'),
                    ],
                    value: s.preferredQuality,
                    onChanged: (id) => ctrl.updateSettings(
                      s.copyWith(preferredQuality: id),
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListRow(
                  title: const Text('下载 GIF（MP4）'),
                  trailing: Switch(
                    value: s.downloadGifs,
                    onChanged: (v) =>
                        ctrl.updateSettings(s.copyWith(downloadGifs: v)),
                  ),
                ),
                const Divider(height: 1),
                ListRow(
                  title: const Text('下载图片'),
                  trailing: Switch(
                    value: s.downloadImages,
                    onChanged: (v) =>
                        ctrl.updateSettings(s.copyWith(downloadImages: v)),
                  ),
                ),
                const Divider(height: 1),
                ListRow(
                  title: const Text('最大并发下载'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: s.maxConcurrent > 1
                            ? () => ctrl.updateSettings(
                                s.copyWith(maxConcurrent: s.maxConcurrent - 1),
                              )
                            : null,
                        child: const Text('−'),
                      ),
                      Text(
                        '${s.maxConcurrent}',
                        style: AppTextStyle.headline.of(context),
                      ),
                      TextButton(
                        onPressed: s.maxConcurrent < 6
                            ? () => ctrl.updateSettings(
                                s.copyWith(maxConcurrent: s.maxConcurrent + 1),
                              )
                            : null,
                        child: const Text('+'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                ListRow(
                  title: const Text('失败自动重试'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: s.maxRetries > 0
                            ? () => ctrl.updateSettings(
                                s.copyWith(maxRetries: s.maxRetries - 1),
                              )
                            : null,
                        child: const Text('−'),
                      ),
                      Text(
                        '${s.maxRetries}',
                        style: AppTextStyle.headline.of(context),
                      ),
                      TextButton(
                        onPressed: s.maxRetries < 5
                            ? () => ctrl.updateSettings(
                                s.copyWith(maxRetries: s.maxRetries + 1),
                              )
                            : null,
                        child: const Text('+'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          _SectionLabel('网络与授权'),
          Card(
            radius: 18,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                Card(
                  fill: const Color(0x00000000),
                  onPressed: () => _editTextDialog(
                    context,
                    title: 'HTTP / SOCKS5 代理',
                    hint: '留空使用系统网络，例：http://127.0.0.1:7890',
                    initialValue: s.proxyUrl,
                    onSave: (v) => ctrl.updateSettings(s.copyWith(proxyUrl: v)),
                  ),
                  padding: EdgeInsets.zero,
                  child: ListRow(
                    leading: const GlyphBadge(
                      glyph: AppGlyphs.link,
                      tone: GlyphTone.connection,
                    ),
                    title: const Text('代理地址'),
                    subtitle: Text(s.proxyUrl.isEmpty ? '跟随系统' : s.proxyUrl),
                  ),
                ),
                const Divider(height: 1),
                Card(
                  fill: const Color(0x00000000),
                  onPressed: () => _editTextDialog(
                    context,
                    title: 'X Cookie',
                    hint: 'auth_token=...; ct0=...',
                    initialValue: s.xCookie,
                    obscure: true,
                    onSave: (v) => ctrl.updateSettings(s.copyWith(xCookie: v)),
                  ),
                  padding: EdgeInsets.zero,
                  child: ListRow(
                    leading: const GlyphBadge(
                      glyph: AppGlyphs.shield,
                      tone: GlyphTone.settings,
                    ),
                    title: const Text('X Cookie'),
                    subtitle: Text(s.xCookie.isEmpty ? '未设置' : '已配置'),
                  ),
                ),
                const Divider(height: 1),
                Card(
                  fill: const Color(0x00000000),
                  onPressed: () => ctrl.requestNotificationPermission(
                    openSettingsIfDenied: true,
                  ),
                  padding: EdgeInsets.zero,
                  child: ListRow(
                    title: const Text('通知权限'),
                    trailing: Text(
                      ctrl.notificationGranted ? '已开启' : '去授权',
                      style: AppTextStyle.caption1
                          .of(context, emphasized: true)
                          .copyWith(
                            color: ctrl.notificationGranted
                                ? cs.primary
                                : cs.error,
                          ),
                    ),
                  ),
                ),
                if (ctrl.liveUpdateSupported) ...[
                  const Divider(height: 1),
                  Card(
                    fill: const Color(0x00000000),
                    onPressed: ctrl.openLiveUpdateSettings,
                    padding: EdgeInsets.zero,
                    child: ListRow(
                      title: const Text('超级岛 / 实时更新'),
                      subtitle: Text(
                        (ctrl.canPostPromoted || ctrl.canShowFocus)
                            ? '已授权系统实时进度展示'
                            : '需在系统通知设置中开启「实时更新 / 焦点通知」',
                      ),
                      trailing: Text(
                        (ctrl.canPostPromoted || ctrl.canShowFocus)
                            ? '已开启'
                            : '去设置',
                        style: AppTextStyle.caption1
                            .of(context, emphasized: true)
                            .copyWith(
                              color: (ctrl.canPostPromoted || ctrl.canShowFocus)
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 18),
          _SectionLabel('X 解析源'),
          Card(
            radius: 18,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                Card(
                  fill: const Color(0x00000000),
                  onPressed: () => _editTextDialog(
                    context,
                    title: 'FxTwitter 实例地址',
                    hint: 'https://api.fxtwitter.com',
                    initialValue: s.fxApiBase,
                    onSave: (v) => ctrl.updateSettings(s.copyWith(fxApiBase: v)),
                  ),
                  padding: EdgeInsets.zero,
                  child: ListRow(
                    title: const Text('FxTwitter 实例地址'),
                    subtitle: Text(s.fxApiBase.isEmpty ? '默认' : s.fxApiBase),
                  ),
                ),
                const Divider(height: 1),
                Card(
                  fill: const Color(0x00000000),
                  onPressed: () => _editTextDialog(
                    context,
                    title: 'VxTwitter 实例地址',
                    hint: 'https://api.vxtwitter.com',
                    initialValue: s.vxApiBase,
                    onSave: (v) => ctrl.updateSettings(s.copyWith(vxApiBase: v)),
                  ),
                  padding: EdgeInsets.zero,
                  child: ListRow(
                    title: const Text('VxTwitter 实例地址'),
                    subtitle: Text(s.vxApiBase.isEmpty ? '默认' : s.vxApiBase),
                  ),
                ),
                const Divider(height: 1),
                ListRow(
                  title: const Text('GraphQL 直连兜底'),
                  trailing: Switch(
                    value: s.enableGraphqlFallback,
                    onChanged: (v) => ctrl.updateSettings(
                      s.copyWith(enableGraphqlFallback: v),
                    ),
                  ),
                ),
                const Divider(height: 1),
                Card(
                  fill: const Color(0x00000000),
                  onPressed: () => _editTextDialog(
                    context,
                    title: 'GraphQL queryId',
                    hint: 'zAz9764BcLZOJ0JU2wrd1A',
                    initialValue: s.graphqlQueryId,
                    onSave: (v) =>
                        ctrl.updateSettings(s.copyWith(graphqlQueryId: v)),
                  ),
                  padding: EdgeInsets.zero,
                  child: ListRow(
                    title: const Text('GraphQL queryId'),
                    subtitle: Text(
                      s.graphqlQueryId.isEmpty ? '默认' : s.graphqlQueryId,
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListRow(
                  title: const Text('HTML Meta 兜底'),
                  trailing: Switch(
                    value: s.enableHtmlMetaFallback,
                    onChanged: (v) => ctrl.updateSettings(
                      s.copyWith(enableHtmlMetaFallback: v),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          _SectionLabel('外观与主题'),
          Card(
            radius: 18,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const GlyphBadge(
                      glyph: AppGlyphs.palette,
                      tone: GlyphTone.settings,
                    ),
                    const SizedBox(width: 12),
                    Text('深浅模式', style: AppTextStyle.headline.of(context)),
                  ],
                ),
                const SizedBox(height: 10),
                SegmentedControl<ThemeMode>(
                  segments: const [
                    (ThemeMode.system, '跟随系统'),
                    (ThemeMode.light, '浅色'),
                    (ThemeMode.dark, '深色'),
                  ],
                  value: ctrl.themeMode,
                  onChanged: ctrl.setThemeMode,
                ),
                const SizedBox(height: 14),
                Text(
                  '动画效果',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 10),
                SegmentedControl<int>(
                  segments: const [
                    (0, '简洁'),
                    (1, '标准'),
                    (2, '极致'),
                  ],
                  value: ctrl.effectLevel,
                  onChanged: ctrl.setEffectLevel,
                ),
                const SizedBox(height: 14),
                Text(
                  '主题色',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    for (final opt in AppController.seedOptions)
                      GestureDetector(
                        onTap: () => ctrl.setSeedColor(opt.color),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: Color(opt.color),
                            shape: BoxShape.circle,
                            border: ctrl.seedColorValue == opt.color
                                ? Border.all(color: cs.onSurface, width: 2.5)
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          _SectionLabel('存储位置'),
          Card(
            radius: 18,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                Card(
                  fill: const Color(0x00000000),
                  padding: EdgeInsets.zero,
                  onPressed: () => _selectStorageDialog(
                    context,
                    kind: 'video',
                    title: '视频 / GIF 目录',
                    currentTarget: s.moviesDir,
                    presets: const [
                      'Movies/PrismX',
                      'DCIM/PrismX',
                      'Download/PrismX',
                    ],
                  ),
                  child: ListRow(
                    leading: const GlyphBadge(
                      glyph: AppGlyphs.folder,
                      tone: GlyphTone.system,
                    ),
                    title: const Text('视频 / GIF 目录'),
                    subtitle: Text(ctrl.storageMoviesPath),
                  ),
                ),
                const Divider(height: 1),
                Card(
                  fill: const Color(0x00000000),
                  padding: EdgeInsets.zero,
                  onPressed: () => _selectStorageDialog(
                    context,
                    kind: 'image',
                    title: '图片目录',
                    currentTarget: s.picturesDir,
                    presets: const [
                      'Pictures/PrismX',
                      'DCIM/PrismX',
                      'Download/PrismX',
                    ],
                  ),
                  child: ListRow(
                    leading: const GlyphBadge(
                      glyph: AppGlyphs.image,
                      tone: GlyphTone.system,
                    ),
                    title: const Text('图片目录'),
                    subtitle: Text(ctrl.storagePicturesPath),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          _SectionLabel('关于与更新'),
          Card(
            radius: 18,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                Card(
                  fill: const Color(0x00000000),
                  padding: EdgeInsets.zero,
                  onPressed: ctrl.checkingUpdate
                      ? null
                      : () => _handleCheckUpdate(context),
                  child: ListRow(
                    leading: const GlyphBadge(
                      glyph: AppGlyphs.update,
                      tone: GlyphTone.data,
                    ),
                    title: const Text('检查更新'),
                    subtitle: Text(
                      ctrl.lastUpdateResult != null &&
                              ctrl.lastUpdateResult!.hasUpdate
                          ? '当前 v${ctrl.appVersionName} · 发现新版本 v${ctrl.lastUpdateResult!.release.version}'
                          : '当前版本 v${ctrl.appVersionName}',
                    ),
                    trailing: ctrl.checkingUpdate
                        ? const ActivityIndicator()
                        : Text(
                            ctrl.lastUpdateResult == null
                                ? '检查'
                                : ctrl.lastUpdateResult!.hasUpdate
                                ? '有新版本'
                                : '已是最新',
                            style: AppTextStyle.caption1
                                .of(context, emphasized: true)
                                .copyWith(
                                  color: ctrl.lastUpdateResult?.hasUpdate == true
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                          ),
                  ),
                ),
                const Divider(height: 1),
                Card(
                  fill: const Color(0x00000000),
                  padding: EdgeInsets.zero,
                  onPressed: () => ctrl.openExternalUrl(UpdateService.repoUrl),
                  child: const ListRow(
                    leading: GlyphBadge(
                      glyph: AppGlyphs.link,
                      tone: GlyphTone.connection,
                    ),
                    title: Text('项目主页'),
                    subtitle: Text('GitHub · zhao242800-alt/prismx'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TextEditDialog extends StatefulWidget {
  const _TextEditDialog({
    required this.title,
    required this.hint,
    required this.initialValue,
    required this.obscure,
    required this.onSave,
  });

  final String title;
  final String hint;
  final String initialValue;
  final bool obscure;
  final ValueChanged<String> onSave;

  @override
  State<_TextEditDialog> createState() => _TextEditDialogState();
}

class _TextEditDialogState extends State<_TextEditDialog> {
  late final TextEditingController _textCtrl;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AlertDialog(
        title: widget.title,
        hasFields: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              widget.onSave(_textCtrl.text.trim());
              Navigator.of(context).pop();
            },
            child: const Text('保存'),
          ),
        ],
        child: TextField(
          controller: _textCtrl,
          obscureText: widget.obscure,
          maxLines: widget.obscure ? 1 : 2,
          decoration: InputDecoration(hintText: widget.hint),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      child: Text(
        text,
        style: AppTextStyle.subheadline
            .of(context, emphasized: true)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({
    required this.controller,
    required this.result,
  });

  final AppController controller;
  final UpdateCheckResult result;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _downloading = false;
  int _received = 0;
  int _total = 0;
  String? _downloadedPath;
  String? _error;
  UpdateCancelToken? _cancelToken;
  DateTime _lastProgressUiAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _startDownload() async {
    if (_downloading) return;
    final token = UpdateCancelToken();
    _lastProgressUiAt = DateTime.fromMillisecondsSinceEpoch(0);
    setState(() {
      _downloading = true;
      _received = 0;
      _total = widget.result.release.apkSize;
      _error = null;
      _cancelToken = token;
    });
    try {
      final file = await widget.controller.downloadUpdateApk(
        widget.result.release,
        cancelToken: token,
        onProgress: (received, total) {
          if (!mounted) return;
          final now = DateTime.now();
          final finished = total > 0 && received >= total;
          if (!finished &&
              now.difference(_lastProgressUiAt).inMilliseconds < 80) {
            return;
          }
          _lastProgressUiAt = now;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadedPath = file.path;
        _cancelToken = null;
      });
      await widget.controller.installApk(file.path);
    } on UpdateCancelledException {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _cancelToken = null;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e is HttpException ? e.message : '$e';
      setState(() {
        _downloading = false;
        _cancelToken = null;
        _error = msg;
      });
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final release = widget.result.release;
    final hasApk =
        release.apkDownloadUrl != null && release.apkDownloadUrl!.isNotEmpty;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : 0.0;
    final pct = (progress * 100).round();

    final actions = <Widget>[
      if (_downloading)
        TextButton(
          onPressed: _cancelDownload,
          child: const Text('取消下载'),
        )
      else ...[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后再说'),
        ),
        TextButton(
          onPressed: () => widget.controller.openExternalUrl(release.htmlUrl),
          child: const Text('前往发布页'),
        ),
        if (_downloadedPath != null)
          TextButton(
            onPressed: () => widget.controller.installApk(_downloadedPath!),
            child: const Text('立即安装'),
          )
        else if (hasApk)
          TextButton(
            onPressed: _startDownload,
            child: const Text('下载更新'),
          ),
      ],
    ];

    return PopScope(
      canPop: !_downloading,
      child: Center(
        child: AlertDialog(
          title: '发现新版本 v${release.version}',
        actions: actions,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前 v${widget.result.currentVersion} → 最新 v${release.version}'
              '${release.apkSize > 0 ? ' · ${formatBytes(release.apkSize)}' : ''}',
              style: AppTextStyle.caption1
                  .of(context, emphasized: true)
                  .copyWith(color: cs.primary),
            ),
            if (release.body.isNotEmpty) ...[
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Text(
                    release.body,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ),
            ],
            if (_downloading) ...[
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 6,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: cs.onSurface.withValues(alpha: 0.14)),
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: _total > 0 ? progress : 0.25,
                        child: ColoredBox(color: cs.primary),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _total > 0
                    ? '正在下载安装包… $pct% (${formatBytes(_received)} / ${formatBytes(_total)})'
                    : '正在下载安装包… ${formatBytes(_received)}',
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(color: cs.onSurfaceVariant),
              ),
            ] else if (_downloadedPath != null) ...[
              const SizedBox(height: 12),
              Text(
                '安装包已下载完成，点击「立即安装」即可升级。',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: cs.primary),
              ),
            ] else if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                '下载失败：$_error',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: cs.error),
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }
}
