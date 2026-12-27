import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as lgw;
import 'package:prism_ui/prism_ui.dart';

import 'icons.dart';
import 'l10n.dart';
import 'pages/history_page.dart';
import 'pages/settings_page.dart';
import 'pages/tasks_page.dart';
import 'state/app_controller.dart';
import 'widgets/prism_page_bar.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const PrismXApp());
}

class PrismXApp extends StatefulWidget {
  const PrismXApp({super.key});

  @override
  State<PrismXApp> createState() => _PrismXAppState();
}

class _PrismXAppState extends State<PrismXApp> with WidgetsBindingObserver {
  final _controller = AppController();
  final _navigatorKey = GlobalKey<NavigatorState>();
  int? _cachedSeedValue;
  ThemeMode? _cachedThemeMode;
  int? _cachedEffectLevel;
  bool? _cachedInitialized;
  String? _cachedInitError;
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;

  void _ensureThemes() {
    final seedValue = _controller.seedColorValue;
    if (_cachedSeedValue == seedValue) return;
    _cachedSeedValue = seedValue;
    final seed = Color(seedValue);
    _lightTheme = ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.light,
        style: ColorStyle.vivid,
      ),
    );
    _darkTheme = ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.dark,
        style: ColorStyle.vivid,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _ensureThemes();
    WidgetsBinding.instance.addObserver(this);
    _controller.settingsListenable.addListener(_onChanged);
    _controller.onBanner = (text, level) {
      final ctx = _navigatorKey.currentContext;
      if (ctx != null) {
        BannerHost.maybeOf(ctx)?.show(text, level: level);
      }
    };
    _controller.init();
    // Pre-warm liquid_glass_widgets shaders after the first frame so opening
    // VideoPlayerPage never stalls the route transition with shader compilation.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        lgw.LiquidGlassWidgets.initialize(enablePerformanceMonitor: false),
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _controller.refreshAll();
      _controller.refreshNotificationPermission();
      _controller.checkClipboardForXUrl();
    }
  }

  void _onChanged() {
    if (!mounted) return;
    final needsAppRebuild =
        _cachedSeedValue != _controller.seedColorValue ||
        _cachedThemeMode != _controller.themeMode ||
        _cachedEffectLevel != _controller.effectLevel ||
        _cachedInitialized != _controller.initialized ||
        _cachedInitError != _controller.initError;
    if (!needsAppRebuild) return;
    _cachedThemeMode = _controller.themeMode;
    _cachedEffectLevel = _controller.effectLevel;
    _cachedInitialized = _controller.initialized;
    _cachedInitError = _controller.initError;
    _ensureThemes();
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.settingsListenable.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _ensureThemes();
    return PrismApp(
      navigatorKey: _navigatorKey,
      title: 'PrismX',
      debugShowCheckedModeBanner: false,
      themeMode: _controller.themeMode,
      liquidGlass: _controller.liquidGlassQuality,
      localizationsDelegates: const [PrismXLocalizations.delegate],
      theme: _lightTheme,
      darkTheme: _darkTheme,
      builder: (context, child) {
        final size = MediaQuery.sizeOf(context);
        final overlayStyle = prismSystemUiOverlayStyle(
          Theme.of(context).brightness,
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: ViewScope(
            size: size,
            isMobile: size.width < 600,
            child: ScrollConfiguration(
              behavior: const _PrismXScrollBehavior(),
              child: child!,
            ),
          ),
        );
      },
      home: _buildHome(),
    );
  }

  Widget _buildHome() {
    if (!_controller.initialized) {
      return const Surface(
        child: Center(child: ActivityIndicator()),
      );
    }
    if (_controller.initError != null) {
      return Surface(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('初始化失败：${_controller.initError}'),
          ),
        ),
      );
    }

    return _HomeShell(controller: _controller);
  }
}

class _HomeShell extends StatefulWidget {
  const _HomeShell({required this.controller});

  final AppController controller;

  @override
  State<_HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<_HomeShell> {
  int _tabIndex = 0;
  final _activeTab = ValueNotifier<int>(0);
  final _pageController = PageController();
  late final List<Widget> _pages;
  double? _dockDownX;
  bool _dockDragged = false;

  @override
  void initState() {
    super.initState();
    final ctrl = widget.controller;
    _pages = [
      _KeepAlivePage(
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: ctrl.tasksListenable,
            builder: (_, _) => TasksPage(controller: ctrl),
          ),
        ),
      ),
      _KeepAlivePage(
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: ctrl.historyListenable,
            builder: (_, _) => HistoryPage(
              controller: ctrl,
              activeTab: _activeTab,
            ),
          ),
        ),
      ),
      _KeepAlivePage(
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: ctrl.settingsListenable,
            builder: (_, _) => SettingsPage(controller: ctrl),
          ),
        ),
      ),
    ];
  }

  @override
  void dispose() {
    _activeTab.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _selectTab(int i) {
    if (_tabIndex == i) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_dockDragged) {
      HapticFeedback.selectionClick();
    }
    _activeTab.value = i;
    setState(() => _tabIndex = i);
    final duration = widget.controller.pageTransitionDuration;
    if (duration == Duration.zero) {
      _pageController.jumpToPage(i);
    } else {
      _pageController.animateToPage(
        i,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        PageView(
          controller: _pageController,
          physics: const NeverScrollableScrollPhysics(),
          children: _pages,
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Listener(
            onPointerDown: (e) {
              _dockDownX = e.localPosition.dx;
              _dockDragged = false;
            },
            onPointerMove: (e) {
              final downX = _dockDownX;
              if (downX != null && (e.localPosition.dx - downX).abs() >= kTouchSlop) {
                _dockDragged = true;
              }
            },
            onPointerCancel: (_) {
              _dockDownX = null;
              _dockDragged = false;
            },
            child: NavigationDock(
              selectedIndex: _tabIndex,
              onSelected: _selectTab,
              destinations: const [
                NavigationDockDestination(glyph: AppGlyphs.download, label: '任务'),
                NavigationDockDestination(glyph: AppGlyphs.history, label: '历史'),
                NavigationDockDestination(glyph: AppGlyphs.settings, label: '设置'),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _KeepAlivePage extends StatefulWidget {
  const _KeepAlivePage({required this.child});

  final Widget child;

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _PrismXScrollBehavior extends BaseScrollBehavior {
  const _PrismXScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
}
