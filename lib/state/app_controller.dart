import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../src/rust/api/prismx_api.dart' as api;
import '../src/rust/core/models.dart';
import '../src/rust/frb_generated.dart';
import '../utils/formatters.dart';

enum HistorySortBy { time, name, platform }

extension AppSettingsCopy on AppSettings {
  AppSettings copyWith({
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
      preferredQuality: preferredQuality ?? this.preferredQuality,
      maxConcurrent: maxConcurrent ?? this.maxConcurrent,
      maxRetries: maxRetries ?? this.maxRetries,
      proxyUrl: proxyUrl ?? this.proxyUrl,
      xCookie: xCookie ?? this.xCookie,
      downloadImages: downloadImages ?? this.downloadImages,
      downloadGifs: downloadGifs ?? this.downloadGifs,
      fxApiBase: fxApiBase ?? this.fxApiBase,
      vxApiBase: vxApiBase ?? this.vxApiBase,
      enableGraphqlFallback: enableGraphqlFallback ?? this.enableGraphqlFallback,
      graphqlQueryId: graphqlQueryId ?? this.graphqlQueryId,
      enableHtmlMetaFallback: enableHtmlMetaFallback ?? this.enableHtmlMetaFallback,
      moviesDir: moviesDir ?? this.moviesDir,
      picturesDir: picturesDir ?? this.picturesDir,
    );
  }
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
  static const _prefHistorySortBy = 'history_sort_by';
  static const _prefHistorySortAsc = 'history_sort_asc';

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
  bool liveUpdateSupported = false;
  bool canPostPromoted = false;
  bool canShowFocus = false;
  int focusProtocol = 0;
  String? initError;
  String storageMoviesPath = 'Movies/PrismX';
  String storagePicturesPath = 'Pictures/PrismX';

  List<DownloadTask> activeTasks = const [];
  List<DownloadTask> historyTasks = const [];
  HistorySortBy historySortBy = HistorySortBy.time;
  bool historySortAscending = false;

  List<DownloadTask> get sortedHistoryTasks {
    if (historyTasks.length <= 1) return historyTasks;
    final list = List<DownloadTask>.of(historyTasks);
    final dir = historySortAscending ? 1 : -1;
    list.sort((a, b) {
      int cmp;
      switch (historySortBy) {
        case HistorySortBy.time:
          cmp = a.updatedAt.compareTo(b.updatedAt) * dir;
        case HistorySortBy.name:
          final nameA = a.author.isNotEmpty
              ? a.author.toLowerCase()
              : a.fileName.toLowerCase();
          final nameB = b.author.isNotEmpty
              ? b.author.toLowerCase()
              : b.fileName.toLowerCase();
          cmp = nameA.compareTo(nameB) * dir;
          if (cmp == 0) {
            cmp = a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()) * dir;
          }
        case HistorySortBy.platform:
          final platA = _platformOrder(a);
          final platB = _platformOrder(b);
          cmp = platA.compareTo(platB) * dir;
          if (cmp == 0) {
            cmp = b.updatedAt.compareTo(a.updatedAt);
          }
      }
      if (cmp != 0) return cmp;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  static int _platformOrder(DownloadTask t) =>
      switch (platformLabelFromUrl(t.sourceUrl, t.tweetId)) {
        'X' => 0,
        'Instagram' => 1,
        '抖音' => 2,
        _ => 3,
      };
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
      final sortStr = prefs.getString(_prefHistorySortBy) ?? 'time';
      historySortBy = switch (sortStr) {
        'name' => HistorySortBy.name,
        'platform' => HistorySortBy.platform,
        _ => HistorySortBy.time,
      };
      historySortAscending = prefs.getBool(_prefHistorySortAsc) ?? false;

      await RustLib.init();

      final paths = await _channel.invokeMapMethod<String, String>('getPaths');
      final dataDir = paths?['dataDir'] ?? '';
      final moviesDir = paths?['moviesDir'] ?? '';
      final picturesDir = paths?['picturesDir'] ?? '';
      storageMoviesPath = moviesDir.isEmpty ? 'Movies/PrismX' : moviesDir;
      storagePicturesPath = picturesDir.isEmpty
          ? 'Pictures/PrismX'
          : picturesDir;

      await api.initCore(
        dataDir: dataDir,
        moviesDir: moviesDir,
        picturesDir: picturesDir,
      );

      settings = await api.getSettings();
      await _syncStorageLabels();
      await refreshAll();

      _eventSub?.cancel();
      _eventSub = api.subscribeEvents().listen(_handleTaskEvent);

      notificationGranted = await Permission.notification.isGranted;
      await _loadLiveUpdateStatus();

      initialized = true;
      _notifySettings();
      _notifyTasks();
      _notifyHistory();

      if (!notificationGranted) {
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
    if (ev.shouldScanMedia && ev.filePath.isNotEmpty) {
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
      onBanner?.call('请先粘贴 X / Instagram / 抖音链接', BannerLevel.warning);
      return false;
    }
    try {
      await _ensureDownloadService();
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
      await _ensureDownloadService();
      await api.retryTask(taskId: taskId);
      await refreshAll();
    } catch (e) {
      onBanner?.call('重试失败：$e', BannerLevel.error);
    }
  }

  Future<void> pause(String taskId) async {
    try {
      await _channel.invokeMethod('pauseTask', {'taskId': taskId});
      await refreshAll();
    } catch (e) {
      onBanner?.call('暂停失败：$e', BannerLevel.error);
    }
  }

  Future<void> resume(String taskId) async {
    try {
      await _channel.invokeMethod('resumeTask', {'taskId': taskId});
      await refreshAll();
    } catch (e) {
      onBanner?.call('继续失败：$e', BannerLevel.error);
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
      if (deleteFile) {
        final target =
            historyTasks.where((t) => t.id == taskId).firstOrNull ??
            activeTasks.where((t) => t.id == taskId).firstOrNull;
        if (target != null && target.filePath.isNotEmpty) {
          try {
            await _channel.invokeMethod('deleteMedia', {
              'path': target.filePath,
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

  Future<void> deleteTaskRecords(
    Iterable<String> taskIds, {
    bool deleteFile = false,
  }) async {
    final ids = taskIds.toSet().toList();
    if (ids.isEmpty) return;
    final byId = <String, DownloadTask>{
      for (final t in activeTasks) t.id: t,
      for (final t in historyTasks) t.id: t,
    };
    var deleted = 0;
    String? lastError;
    for (final taskId in ids) {
      try {
        if (deleteFile) {
          final target = byId[taskId];
          if (target != null && target.filePath.isNotEmpty) {
            try {
              await _channel.invokeMethod('deleteMedia', {
                'path': target.filePath,
              });
            } catch (_) {}
          }
        }
        await api.deleteTask(taskId: taskId, deleteFile: deleteFile);
        deleted++;
      } catch (e) {
        lastError = e.toString();
      }
    }
    if (deleted > 0) {
      onBanner?.call(
        deleteFile ? '已删除 $deleted 条记录与本地文件' : '已删除 $deleted 条记录',
        BannerLevel.info,
      );
    } else if (lastError != null) {
      onBanner?.call('删除失败：$lastError', BannerLevel.error);
    }
    await refreshAll();
  }

  Future<void> openMedia(String filePath, String mediaKind) async {
    if (filePath.isEmpty) return;
    try {
      await _channel.invokeMethod('openMedia', {
        'path': filePath,
        'mediaKind': mediaKind,
      });
    } catch (e) {
      onBanner?.call('打开失败：$e', BannerLevel.error);
    }
  }

  Future<void> shareMedia(String filePath, String mediaKind) async {
    if (filePath.isEmpty) return;
    try {
      await _channel.invokeMethod('shareMedia', {
        'path': filePath,
        'mediaKind': mediaKind,
      });
    } catch (e) {
      onBanner?.call('分享失败：$e', BannerLevel.error);
    }
  }

  Future<void> clearFinishedQueue() async {
    try {
      await api.clearNonRunningTasks();
      await refreshAll();
    } catch (_) {}
  }

  Future<void> redownload(DownloadTask task) async {
    try {
      await _ensureDownloadService();
      await api.submitUrl(rawText: task.sourceUrl);
      await refreshAll();
    } catch (e) {
      onBanner?.call('重新下载失败：$e', BannerLevel.error);
    }
  }

  Future<void> _syncStorageLabels() async {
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
    final next = settings.copyWith(
      moviesDir: kind == 'image' ? settings.moviesDir : target,
      picturesDir: kind == 'image' ? target : settings.picturesDir,
    );
    await updateSettings(next);
  }

  Future<void> pickStorageDirectory(String kind) async {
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
      if (storageChanged) {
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

  Future<void> setHistorySort({
    HistorySortBy? sortBy,
    bool? ascending,
  }) async {
    final nextSort = sortBy ?? historySortBy;
    final nextAsc = ascending ?? historySortAscending;
    if (nextSort == historySortBy && nextAsc == historySortAscending) return;
    historySortBy = nextSort;
    historySortAscending = nextAsc;
    _notifyHistory();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefHistorySortBy, switch (nextSort) {
      HistorySortBy.name => 'name',
      HistorySortBy.platform => 'platform',
      HistorySortBy.time => 'time',
    });
    await prefs.setBool(_prefHistorySortAsc, nextAsc);
  }

  Future<void> setEffectLevel(int level) async {
    final clamped = level.clamp(0, 2);
    if (effectLevel == clamped) return;
    effectLevel = clamped;
    _notifySettings();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefEffectLevel, clamped);
  }

  Future<void> _ensureDownloadService() async {
    try {
      await _channel.invokeMethod('ensureDownloadService');
    } catch (_) {}
  }

  Future<bool> _loadLiveUpdateStatus() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getLiveUpdateStatus',
      );
      if (res == null) return false;
      final nextSupported = res['supported'] == true;
      final nextPromoted = res['canPostPromoted'] == true;
      final nextFocus = res['canShowFocus'] == true;
      final nextProto = (res['focusProtocol'] as num?)?.toInt() ?? 0;
      final changed =
          nextSupported != liveUpdateSupported ||
          nextPromoted != canPostPromoted ||
          nextFocus != canShowFocus ||
          nextProto != focusProtocol;
      liveUpdateSupported = nextSupported;
      canPostPromoted = nextPromoted;
      canShowFocus = nextFocus;
      focusProtocol = nextProto;
      return changed;
    } catch (_) {
      return false;
    }
  }

  Future<void> openLiveUpdateSettings() async {
    try {
      await _channel.invokeMethod('openLiveUpdateSettings');
    } catch (_) {}
  }

  Future<void> refreshNotificationPermission() async {
    final granted = await Permission.notification.isGranted;
    final liveChanged = await _loadLiveUpdateStatus();
    if (granted != notificationGranted || liveChanged) {
      notificationGranted = granted;
      _notifySettings();
    }
  }

  Future<void> requestNotificationPermission() async {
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
