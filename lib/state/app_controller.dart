import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../src/rust/api/prismx_api.dart' as api;
import '../src/rust/core/models.dart';
import '../src/rust/frb_generated.dart';

AppSettings copyAppSettings(
  AppSettings s, {
  String? preferredQuality,
  int? maxConcurrent,
  int? maxRetries,
  String? proxyUrl,
  String? xCookie,
  bool? downloadImages,
  bool? downloadGifs,
  String? fxApiBase,
  String? vxApiBase,
  bool? enableGraphqlFallback,
  String? graphqlQueryId,
  bool? enableHtmlMetaFallback,
  String? moviesDir,
  String? picturesDir,
}) {
  return AppSettings(
    preferredQuality: preferredQuality ?? s.preferredQuality,
    maxConcurrent: maxConcurrent ?? s.maxConcurrent,
    maxRetries: maxRetries ?? s.maxRetries,
    proxyUrl: proxyUrl ?? s.proxyUrl,
    xCookie: xCookie ?? s.xCookie,
    downloadImages: downloadImages ?? s.downloadImages,
    downloadGifs: downloadGifs ?? s.downloadGifs,
    fxApiBase: fxApiBase ?? s.fxApiBase,
    vxApiBase: vxApiBase ?? s.vxApiBase,
    enableGraphqlFallback: enableGraphqlFallback ?? s.enableGraphqlFallback,
    graphqlQueryId: graphqlQueryId ?? s.graphqlQueryId,
    enableHtmlMetaFallback: enableHtmlMetaFallback ?? s.enableHtmlMetaFallback,
    moviesDir: moviesDir ?? s.moviesDir,
    picturesDir: picturesDir ?? s.picturesDir,
  );
}

class _Signal extends ChangeNotifier {
  void ping() => notifyListeners();
}

class AppController extends ChangeNotifier {
  final _tasksSignal = _Signal();
  final _historySignal = _Signal();
  final _settingsSignal = _Signal();

  Listenable get tasksListenable => _tasksSignal;
  Listenable get historyListenable => _historySignal;
  Listenable get settingsListenable => _settingsSignal;

  void _notifyTasks() {
    _tasksSignal.ping();
    notifyListeners();
  }

  void _notifyHistory() {
    _historySignal.ping();
    notifyListeners();
  }

  void _notifySettings() {
    _settingsSignal.ping();
    notifyListeners();
  }
  static const _channel = MethodChannel('com.prismx.app/native');
  static const _prefThemeMode = 'theme_mode';
  static const _prefSeedColor = 'seed_color';
  static const _prefEffectLevel = 'effect_level';

  static const seedOptions = <({String name, int color})>[
    (name: '极光蓝', color: 0xFF007AFF),
    (name: '靛青紫', color: 0xFF5856D6),
    (name: '薄荷青', color: 0xFF00A896),
    (name: '珊瑚红', color: 0xFFFF3B30),
    (name: '琥珀橙', color: 0xFFFF9500),
    (name: '石墨灰', color: 0xFF636366),
  ];

  bool initialized = false;
  bool notificationGranted = true;
  String? initError;
  String storageMoviesPath = 'Movies/PrismX';
  String storagePicturesPath = 'Pictures/PrismX';

  List<DownloadTask> activeTasks = const [];
  List<DownloadTask> historyTasks = const [];
  AppSettings settings = const AppSettings(
    preferredQuality: 'best',
    maxConcurrent: 3,
    maxRetries: 2,
    proxyUrl: '',
    xCookie: '',
    downloadImages: true,
    downloadGifs: true,
    fxApiBase: '',
    vxApiBase: '',
    enableGraphqlFallback: false,
    graphqlQueryId: '',
    enableHtmlMetaFallback: true,
    moviesDir: '',
    picturesDir: '',
  );

  ThemeMode themeMode = ThemeMode.system;
  int seedColorValue = 0xFF007AFF;
  int effectLevel = 2; // 0: 简洁, 1: 标准, 2: 极致

  LiquidGlassQuality? get liquidGlassQuality => switch (effectLevel) {
    0 => null,
    1 => LiquidGlassQuality.standard,
    _ => LiquidGlassQuality.ultra,
  };

  Duration get pageTransitionDuration => switch (effectLevel) {
    0 => Duration.zero,
    1 => const Duration(milliseconds: 220),
    _ => const Duration(milliseconds: 280),
  };

  String? detectedClipboardUrl;
  String? _dismissedClipboardUrl;

  StreamSubscription<TaskEvent>? _eventSub;
  Timer? _refreshDebounce;
  void Function(String text, BannerLevel level)? onBanner;

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final modeStr = prefs.getString(_prefThemeMode) ?? 'system';
      themeMode = switch (modeStr) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      seedColorValue = prefs.getInt(_prefSeedColor) ?? 0xFF007AFF;
      effectLevel = (prefs.getInt(_prefEffectLevel) ?? 2).clamp(0, 2);

      await RustLib.init();

      String dataDir;
      String moviesDir;
      String picturesDir;

      if (Platform.isAndroid) {
        final paths = await _channel.invokeMapMethod<String, String>(
          'getPaths',
        );
        dataDir = paths?['dataDir'] ?? '';
        moviesDir = paths?['moviesDir'] ?? '';
        picturesDir = paths?['picturesDir'] ?? '';
        storageMoviesPath = moviesDir.isEmpty ? 'Movies/PrismX' : moviesDir;
        storagePicturesPath = picturesDir.isEmpty
            ? 'Pictures/PrismX'
            : picturesDir;
      } else {
        final support = await getApplicationSupportDirectory();
        dataDir = '${support.path}${Platform.pathSeparator}prismx';
        final docs = await getApplicationDocumentsDirectory();
        moviesDir = '${docs.path}${Platform.pathSeparator}PrismX_Movies';
        picturesDir = '${docs.path}${Platform.pathSeparator}PrismX_Pictures';
        storageMoviesPath = moviesDir;
        storagePicturesPath = picturesDir;
      }

      await api.initCore(
        dataDir: dataDir,
        moviesDir: moviesDir,
        picturesDir: picturesDir,
      );

      settings = await api.getSettings();
      if (Platform.isAndroid) {
        await _syncStorageLabels();
      }
      await refreshAll();

      _eventSub?.cancel();
      _eventSub = api.subscribeEvents().listen(_handleTaskEvent);

      if (Platform.isAndroid) {
        notificationGranted = await Permission.notification.isGranted;
      }

      initialized = true;
      _notifySettings();
      _notifyTasks();
      _notifyHistory();

      if (Platform.isAndroid && !notificationGranted) {
        await requestNotificationPermission();
      }
      await checkClipboardForXUrl();
    } catch (e) {
      initError = e.toString();
      initialized = true;
      _notifySettings();
    }
  }

  void _handleTaskEvent(TaskEvent ev) {
    if (ev.shouldScanMedia && ev.filePath.isNotEmpty && Platform.isAndroid) {
      _channel
          .invokeMethod('scanMedia', {
            'path': ev.filePath,
            'taskId': ev.taskId,
            'mediaKind': ev.mediaKind,
          })
          .then((_) => refreshAll())
          .catchError((_) {});
    }
    if (ev.status == 'completed') {
      onBanner?.call('${ev.title}：${ev.message}', BannerLevel.success);
    } else if (ev.status == 'skipped') {
      onBanner?.call(ev.message, BannerLevel.info);
    } else if (ev.status == 'failed') {
      onBanner?.call('${ev.title}：${ev.message}', BannerLevel.error);
    }

    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 120), () {
      refreshAll();
    });
  }

  Future<void> refreshAll() async {
    try {
      final results = await Future.wait([
        api.listActiveTasks(),
        api.listHistoryTasks(),
      ]);
      final nextActive = results[0];
      final nextHistory = results[1];
      final historyChanged =
          nextHistory.length != historyTasks.length ||
          !_sameTaskSnapshot(historyTasks, nextHistory);
      activeTasks = nextActive;
      historyTasks = nextHistory;
      _notifyTasks();
      if (historyChanged) {
        _notifyHistory();
      }
    } catch (_) {}
  }

  static bool _sameTaskSnapshot(List<DownloadTask> a, List<DownloadTask> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].updatedAt != b[i].updatedAt ||
          a[i].filePath != b[i].filePath ||
          a[i].localThumbPath != b[i].localThumbPath) {
        return false;
      }
    }
    return true;
  }

  Future<bool> submitRawText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      onBanner?.call('请先粘贴 X / Twitter 链接', BannerLevel.warning);
      return false;
    }
    try {
      await api.submitUrl(rawText: trimmed);
      if (detectedClipboardUrl != null &&
          trimmed.contains(detectedClipboardUrl!)) {
        _dismissedClipboardUrl = detectedClipboardUrl;
        detectedClipboardUrl = null;
      }
      onBanner?.call('已加入下载队列', BannerLevel.info);
      await refreshAll();
      return true;
    } catch (e) {
      onBanner?.call('$e', BannerLevel.error);
      return false;
    }
  }

  Future<void> retry(String taskId) async {
    try {
      await api.retryTask(taskId: taskId);
      await refreshAll();
    } catch (e) {
      onBanner?.call('重试失败：$e', BannerLevel.error);
    }
  }

  Future<void> cancel(String taskId) async {
    try {
      await api.cancelTask(taskId: taskId);
      await refreshAll();
    } catch (e) {
      onBanner?.call('取消失败：$e', BannerLevel.error);
    }
  }

  Future<void> deleteTaskRecord(String taskId, {bool deleteFile = false}) async {
    try {
      if (deleteFile && Platform.isAndroid) {
        final target =
            historyTasks.where((t) => t.id == taskId).firstOrNull ??
            activeTasks.where((t) => t.id == taskId).firstOrNull;
        if (target != null && target.filePath.startsWith('content://')) {
          try {
            await _channel.invokeMethod('deleteContentUri', {
              'uri': target.filePath,
            });
          } catch (_) {}
        }
      }
      await api.deleteTask(taskId: taskId, deleteFile: deleteFile);
      onBanner?.call(deleteFile ? '已删除记录与本地文件' : '已删除记录', BannerLevel.info);
      await refreshAll();
    } catch (e) {
      onBanner?.call('删除失败：$e', BannerLevel.error);
    }
  }

  Future<void> openMedia(String filePath, String mediaKind) async {
    if (filePath.isEmpty) return;
    if (Platform.isAndroid && filePath.startsWith('content://')) {
      try {
        await _channel.invokeMethod('openMedia', {
          'path': filePath,
          'mediaKind': mediaKind,
        });
        return;
      } catch (e) {
        onBanner?.call('打开失败：$e', BannerLevel.error);
        return;
      }
    }
    await OpenFilex.open(filePath);
  }

  Future<void> shareMedia(String filePath, String mediaKind) async {
    if (filePath.isEmpty) return;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('shareMedia', {
          'path': filePath,
          'mediaKind': mediaKind,
        });
        return;
      } catch (e) {
        onBanner?.call('分享失败：$e', BannerLevel.error);
        return;
      }
    }
    await SharePlus.instance.share(ShareParams(files: [XFile(filePath)]));
  }

  Future<void> clearFinishedQueue() async {
    try {
      await api.clearNonRunningTasks();
      await refreshAll();
    } catch (_) {}
  }

  Future<void> redownload(DownloadTask task) async {
    try {
      await api.submitUrl(rawText: task.sourceUrl);
      await refreshAll();
    } catch (e) {
      onBanner?.call('重新下载失败：$e', BannerLevel.error);
    }
  }

  Future<void> _syncStorageLabels() async {
    if (!Platform.isAndroid) return;
    final mLabel = await _channel.invokeMethod<String>('setStorageTarget', {
      'kind': 'video',
      'target': settings.moviesDir,
    });
    final pLabel = await _channel.invokeMethod<String>('setStorageTarget', {
      'kind': 'image',
      'target': settings.picturesDir,
    });
    if (mLabel != null && mLabel.isNotEmpty) storageMoviesPath = mLabel;
    if (pLabel != null && pLabel.isNotEmpty) storagePicturesPath = pLabel;
  }

  Future<void> setStorageTarget(String kind, String target) async {
    final next = copyAppSettings(
      settings,
      moviesDir: kind == 'image' ? settings.moviesDir : target,
      picturesDir: kind == 'image' ? target : settings.picturesDir,
    );
    await updateSettings(next);
  }

  Future<void> pickStorageDirectory(String kind) async {
    if (!Platform.isAndroid) return;
    try {
      final res = await _channel.invokeMapMethod<String, String>(
        'pickDirectory',
        {'kind': kind},
      );
      final uri = res?['uri'];
      if (uri != null && uri.isNotEmpty) {
        await setStorageTarget(kind, uri);
      }
    } catch (e) {
      onBanner?.call('选择目录失败：$e', BannerLevel.error);
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    final storageChanged =
        next.moviesDir != settings.moviesDir ||
        next.picturesDir != settings.picturesDir;
    settings = next;
    _notifySettings();
    try {
      await api.saveSettings(settings: next);
      if (Platform.isAndroid && storageChanged) {
        await _syncStorageLabels();
        _notifySettings();
      }
      onBanner?.call('设置已保存', BannerLevel.success);
    } catch (e) {
      onBanner?.call('保存设置失败：$e', BannerLevel.error);
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    _notifySettings();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefThemeMode, switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    });
  }

  Future<void> setSeedColor(int colorValue) async {
    seedColorValue = colorValue;
    _notifySettings();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefSeedColor, colorValue);
  }

  Future<void> setEffectLevel(int level) async {
    final clamped = level.clamp(0, 2);
    if (effectLevel == clamped) return;
    effectLevel = clamped;
    _notifySettings();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefEffectLevel, clamped);
  }

  Future<void> refreshNotificationPermission() async {
    if (!Platform.isAndroid) return;
    final granted = await Permission.notification.isGranted;
    if (granted != notificationGranted) {
      notificationGranted = granted;
      _notifySettings();
    }
  }

  Future<void> requestNotificationPermission() async {
    if (!Platform.isAndroid) return;
    final res = await Permission.notification.request();
    notificationGranted = res.isGranted;
    _notifySettings();
  }

  Future<void> checkClipboardForXUrl() async {
    if (!initialized) return;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isEmpty) return;
      final url = await api.extractXUrl(text: text);
      if (url != null && url != _dismissedClipboardUrl && url != detectedClipboardUrl) {
        detectedClipboardUrl = url;
        _notifyTasks();
      }
    } catch (_) {}
  }

  void dismissClipboardPrompt() {
    _dismissedClipboardUrl = detectedClipboardUrl;
    detectedClipboardUrl = null;
    _notifyTasks();
  }

  @override
  void dispose() {
    _refreshDebounce?.cancel();
    _eventSub?.cancel();
    _tasksSignal.dispose();
    _historySignal.dispose();
    _settingsSignal.dispose();
    super.dispose();
  }
}
