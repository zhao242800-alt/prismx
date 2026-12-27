import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as lgw;
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:video_player/video_player.dart';

import '../icons.dart';
import '../utils/formatters.dart';
import '../widgets/prism_page_bar.dart';

class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.filePath,
    required this.title,
    this.subtitle = '',
    this.thumbPath = '',
  });

  final String filePath;
  final String title;
  final String subtitle;
  final String thumbPath;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage>
    with TickerProviderStateMixin {
  VideoPlayerController? _controller;
  String? _error;
  bool _muted = false;
  bool _controlsVisible = true;
  bool _scrubbing = false;
  double _scrubValue = 0.0;
  bool _wasPlayingBeforeScrub = false;
  DateTime _lastSeekAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _orientationChanged = false;
  bool _playerInitStarted = false;
  bool _routeSettled = false;
  Orientation? _lastOrientation;
  Animation<double>? _routeAnim;

  final _transformController = TransformationController();
  late final AnimationController _controlsAnim;
  late final Animation<double> _controlsOpacity;
  late final AnimationController _zoomAnimController;
  Animation<Matrix4>? _zoomAnimation;
  TapDownDetails? _doubleTapDetails;
  Size _viewportSize = Size.zero;

  @override
  void initState() {
    super.initState();
    unawaited(
      lgw.LiquidGlassWidgets.initialize(enablePerformanceMonitor: false),
    );
    _controlsAnim = AnimationController(
      vsync: this,
      value: 0.0,
      duration: const Duration(milliseconds: 110),
      reverseDuration: const Duration(milliseconds: 95),
    );
    _controlsOpacity = CurvedAnimation(
      parent: _controlsAnim,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    _zoomAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(_onZoomTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final orientation = MediaQuery.orientationOf(context);
    if (_lastOrientation != null && _lastOrientation != orientation) {
      _resetZoom(animate: false);
    }
    _lastOrientation = orientation;

    final anim = ModalRoute.of(context)?.animation;
    if (anim != null && anim != _routeAnim) {
      _routeAnim?.removeStatusListener(_onRouteAnimStatus);
      _routeAnim = anim;
      anim.addStatusListener(_onRouteAnimStatus);
    }

    if (!_playerInitStarted) {
      if (anim == null || anim.status == AnimationStatus.completed) {
        _playerInitStarted = true;
        _routeSettled = true;
        _controlsAnim.value = 1.0;
        _initPlayer();
      }
    }
  }

  void _onRouteAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_playerInitStarted) {
      _playerInitStarted = true;
      if (mounted) {
        setState(() => _routeSettled = true);
        if (_controlsVisible) {
          _controlsAnim.forward();
        }
      }
      _initPlayer();
    }
  }

  Future<void> _initPlayer() async {
    try {
      final VideoPlayerController ctrl;
      if (widget.filePath.startsWith('content://')) {
        ctrl = VideoPlayerController.contentUri(Uri.parse(widget.filePath));
      } else {
        final file = File(widget.filePath);
        if (!await file.exists()) {
          if (mounted) setState(() => _error = '本地文件不存在，可能已被移动或删除');
          return;
        }
        ctrl = VideoPlayerController.file(file);
      }
      await ctrl.initialize();
      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      await ctrl.setLooping(true);
      await ctrl.play();
      if (mounted) {
        setState(() => _controller = ctrl);
      } else {
        await ctrl.dispose();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '无法播放视频: $e');
    }
  }

  void _onZoomTick() {
    final anim = _zoomAnimation;
    if (anim != null) {
      _transformController.value = anim.value;
    }
  }

  void _animateTransformTo(Matrix4 target, {bool animate = true}) {
    final glassOn = mounted && LiquidGlassScope.of(context);
    if (!animate || !glassOn) {
      _zoomAnimController.stop();
      _transformController.value = target;
      return;
    }
    _zoomAnimation = Matrix4Tween(
      begin: _transformController.value.clone(),
      end: target,
    ).animate(
      CurvedAnimation(
        parent: _zoomAnimController,
        curve: Curves.easeOutCubic,
      ),
    );
    _zoomAnimController.forward(from: 0);
  }

  void _resetZoom({bool animate = true}) {
    if (_transformController.value.isIdentity()) return;
    _animateTransformTo(Matrix4.identity(), animate: animate);
  }

  void _handleDoubleTapZoom() {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized || _error != null) return;
    HapticFeedback.selectionClick();
    final currentScale = _transformController.value.getMaxScaleOnAxis();
    if (currentScale > 1.05) {
      _resetZoom();
      return;
    }
    const targetScale = 2.5;
    final size = _viewportSize;
    final focal = _doubleTapDetails?.localPosition ??
        Offset(size.width / 2, size.height / 2);
    final tx = (focal.dx * (1 - targetScale)).clamp(
      size.width * (1 - targetScale),
      0.0,
    );
    final ty = (focal.dy * (1 - targetScale)).clamp(
      size.height * (1 - targetScale),
      0.0,
    );
    final target = Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(targetScale, targetScale, 1, 1);
    _animateTransformTo(target);
  }

  Future<void> _toggleOrientation() async {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final nextLandscape = !isLandscape;
    _orientationChanged = true;
    _resetZoom(animate: false);
    if (nextLandscape) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void _toggleControls() {
    final next = !_controlsVisible;
    setState(() => _controlsVisible = next);
    if (next) {
      _controlsAnim.forward();
    } else {
      _controlsAnim.reverse();
    }
  }

  void _togglePlayPause() {
    final ctrl = _controller;
    if (ctrl == null) return;
    HapticFeedback.selectionClick();
    if (ctrl.value.isPlaying) {
      ctrl.pause();
    } else {
      ctrl.play();
    }
  }

  void _toggleMute() {
    final ctrl = _controller;
    if (ctrl == null) return;
    HapticFeedback.selectionClick();
    setState(() => _muted = !_muted);
    ctrl.setVolume(_muted ? 0 : 1);
  }

  void _seekToFraction(double v, {bool force = false}) {
    final ctrl = _controller;
    if (ctrl == null) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastSeekAt).inMilliseconds < 60) return;
    _lastSeekAt = now;
    final ms = (v.clamp(0.0, 1.0) * ctrl.value.duration.inMilliseconds).round();
    ctrl.seekTo(Duration(milliseconds: ms));
  }

  void _onScrubTap(double v) {
    _seekToFraction(v, force: true);
  }

  void _onScrubStart(double v) {
    final ctrl = _controller;
    if (ctrl == null) return;
    _wasPlayingBeforeScrub = ctrl.value.isPlaying;
    if (_wasPlayingBeforeScrub) ctrl.pause();
    setState(() {
      _scrubbing = true;
      _scrubValue = v;
    });
    _seekToFraction(v, force: true);
  }

  void _onScrubUpdate(double v) {
    if (_controller == null) return;
    setState(() => _scrubValue = v);
    _seekToFraction(v);
  }

  void _onScrubEnd() {
    if (!_scrubbing) return;
    final ctrl = _controller;
    final shouldResume = _wasPlayingBeforeScrub;
    _wasPlayingBeforeScrub = false;
    _seekToFraction(_scrubValue, force: true);
    setState(() => _scrubbing = false);
    if (ctrl != null && shouldResume) ctrl.play();
  }

  @override
  void dispose() {
    _routeAnim?.removeStatusListener(_onRouteAnimStatus);
    if (_orientationChanged) {
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    _controlsAnim.dispose();
    _zoomAnimController.dispose();
    _transformController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  static const lgw.LiquidGlassSettings _ultraGlassSettings =
      lgw.LiquidGlassSettings(
        glassColor: Color(0x24101218),
        bodyMode: lgw.GlassBodyMode.clear,
        saturation: 1.16,
        blur: 1.5,
        blurWeight: 1.0,
        frost: 0,
        thickness: 34,
        refractiveIndex: 1.24,
        lensModel: lgw.GlassLensModel.paraxial,
        lightAngle: lgw.GlassDefaults.lightAngle,
        lightIntensity: 0.16,
        ambientStrength: 0.04,
        fresnelStrength: 0.24,
        chromaticAberration: 0.0,
        edgeAbsorption: 0.0,
        rimShade: 0.0,
        rimShadeEnds: 0.0,
        rimLight: 0.90,
        shadowElevation: 0,
        sizeAdaptive: true,
      );

  static const lgw.LiquidGlassSettings _standardGlassSettings =
      lgw.LiquidGlassSettings(
        glassColor: Color(0x32101218),
        bodyMode: lgw.GlassBodyMode.clear,
        saturation: 1.14,
        blur: 4.0,
        blurWeight: 1.0,
        frost: 0,
        thickness: 28,
        refractiveIndex: 1.22,
        lensModel: lgw.GlassLensModel.paraxial,
        lightAngle: lgw.GlassDefaults.lightAngle,
        lightIntensity: 0.14,
        ambientStrength: 0.04,
        fresnelStrength: 0.22,
        chromaticAberration: 0.0,
        edgeAbsorption: 0.0,
        rimShade: 0.0,
        rimShadeEnds: 0.0,
        rimLight: 0.80,
        shadowElevation: 0,
        sizeAdaptive: true,
      );

  static const List<BoxShadow> _glassShadows = [
    BoxShadow(
      color: Color(0x42000000),
      blurRadius: 16,
      spreadRadius: -1,
      offset: Offset(0, 6),
    ),
    BoxShadow(
      color: Color(0x24000000),
      blurRadius: 4,
      offset: Offset(0, 1.5),
    ),
  ];

  static const lgw.AnchorStretchSettings _buttonStretchSettings =
      lgw.AnchorStretchSettings(
        intensity: 0.42,
        squashFactor: 0.28,
        translationDamping: 0.20,
        bounciness: 0.16,
      );

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    final glassOn = LiquidGlassScope.of(context);
    final ultra =
        LiquidGlassScope.qualityOf(context) == LiquidGlassQuality.ultra;
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final hasThumb = widget.thumbPath.isNotEmpty;
    final playerReady =
        ctrl != null && ctrl.value.isInitialized && _error == null;

    final lgw.GlassQuality glassQuality =
        ultra ? lgw.GlassQuality.premium : lgw.GlassQuality.standard;
    final lgw.LiquidGlassSettings glassSettings =
        ultra ? _ultraGlassSettings : _standardGlassSettings;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: prismSystemUiOverlayStyle(Brightness.dark),
      child: lgw.GlassTheme(
        data: const lgw.GlassThemeData.ios27(brightness: Brightness.dark),
        child: Surface(
          color: const Color(0xFF0A0A0D),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Zero-shader ambient backdrop for letterboxed videos.
              if (hasThumb)
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.file(
                          File(widget.thumbPath),
                          fit: BoxFit.cover,
                          cacheWidth: 36,
                          filterQuality: FilterQuality.medium,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                        const ColoredBox(color: Color(0x88000000)),
                      ],
                    ),
                  ),
                ),

              // Full-bleed video canvas with pinch-to-zoom & double-tap zoom
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _viewportSize = constraints.biggest;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onDoubleTapDown: (d) => _doubleTapDetails = d,
                      onDoubleTap: _handleDoubleTapZoom,
                      child: InteractiveViewer(
                        transformationController: _transformController,
                        minScale: 1.0,
                        maxScale: 4.0,
                        panEnabled: playerReady,
                        scaleEnabled: playerReady,
                        clipBehavior: Clip.none,
                        onInteractionStart: (_) => _zoomAnimController.stop(),
                        child: SizedBox(
                          width: constraints.maxWidth,
                          height: constraints.maxHeight,
                          child: Center(
                            child: _error != null
                                ? Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Text(
                                      _error!,
                                      style: AppTextStyle.body
                                          .of(context)
                                          .copyWith(
                                            color: const Color(0xFFFFFFFF),
                                          ),
                                      textAlign: TextAlign.center,
                                    ),
                                  )
                                : ctrl == null || !ctrl.value.isInitialized
                                ? Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      if (hasThumb)
                                        Image.file(
                                          File(widget.thumbPath),
                                          fit: BoxFit.contain,
                                          cacheWidth: 540,
                                          gaplessPlayback: true,
                                          errorBuilder: (_, _, _) =>
                                              const SizedBox.shrink(),
                                        ),
                                      const ActivityIndicator(),
                                    ],
                                  )
                                : AspectRatio(
                                    aspectRatio: ctrl.value.aspectRatio > 0
                                        ? ctrl.value.aspectRatio
                                        : 16 / 9,
                                    child: VideoPlayer(ctrl),
                                  ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

              // Subtle top/bottom edge scrims for text legibility
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: 118,
                child: IgnorePointer(
                  child: FadeTransition(
                    opacity: _controlsOpacity,
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x52000000), Color(0x00000000)],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 140,
                child: IgnorePointer(
                  child: FadeTransition(
                    opacity: _controlsOpacity,
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [Color(0x5C000000), Color(0x00000000)],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // Top floating toolbar powered by liquid_glass_widgets.
              // Deferred until the CardPageRoute push animation settles so
              // BackdropFilter + SDF glass layers never stall route frames.
              if (_routeSettled)
                Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: _BarDragGuard(
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Row(
                          children: [
                            _PlayerGlassLayerScope(
                              glassOn: glassOn,
                              visibilityAnimation: _controlsOpacity,
                              quality: glassQuality,
                              settings: glassSettings,
                              shadows: _glassShadows,
                              blendAmount: 0.0,
                              clipExpansion: const EdgeInsets.all(24),
                              child: _PlayerGlassCircleButton(
                                glassOn: glassOn,
                                visibilityAnimation: _controlsOpacity,
                                quality: glassQuality,
                                settings: glassSettings,
                                shadows: _glassShadows,
                                stretchSettings: _buttonStretchSettings,
                                useOwnLayer: false,
                                size: 44,
                                semanticLabel: '返回',
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  Navigator.of(context).pop();
                                },
                                icon: const GlyphIcon(
                                  Glyphs.chevronBack,
                                  size: 20,
                                  color: Color(0xFFFFFFFF),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FadeTransition(
                                opacity: _controlsOpacity,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      widget.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyle.headline
                                          .of(context, emphasized: true)
                                          .copyWith(
                                            color: const Color(0xFFFFFFFF),
                                            shadows: const [
                                              Shadow(
                                                color: Color(0x88000000),
                                                blurRadius: 8,
                                                offset: Offset(0, 1),
                                              ),
                                            ],
                                          ),
                                    ),
                                    if (widget.subtitle.isNotEmpty)
                                      Text(
                                        widget.subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTextStyle.caption2
                                            .of(context)
                                            .copyWith(
                                              color: const Color(0xE0FFFFFF),
                                              shadows: const [
                                                Shadow(
                                                  color: Color(0x88000000),
                                                  blurRadius: 6,
                                                  offset: Offset(0, 1),
                                                ),
                                              ],
                                            ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            _PlayerGlassLayerScope(
                              glassOn: glassOn,
                              visibilityAnimation: _controlsOpacity,
                              quality: glassQuality,
                              settings: glassSettings,
                              shadows: _glassShadows,
                              blendAmount: 0.0,
                              clipExpansion: const EdgeInsets.all(24),
                              child: _PlayerGlassCircleButton(
                                glassOn: glassOn,
                                visibilityAnimation: _controlsOpacity,
                                quality: glassQuality,
                                settings: glassSettings,
                                shadows: _glassShadows,
                                stretchSettings: _buttonStretchSettings,
                                useOwnLayer: false,
                                size: 44,
                                semanticLabel:
                                    isLandscape ? '切换竖屏' : '切换横屏',
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  _toggleOrientation();
                                },
                                icon: GlyphIcon(
                                  isLandscape
                                      ? AppGlyphs.toPortrait
                                      : AppGlyphs.toLandscape,
                                  size: 19,
                                  color: const Color(0xFFFFFFFF),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // Bottom floating playback bar sharing one LiquidGlassLayer so
              // Play/Pause, Scrub capsule, and Mute share a single backdrop
              // pass, render SDF-matched depth shadows, and fuse cleanly on
              // press/drag without per-button white glow rings.
              if (playerReady)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: _BarDragGuard(
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          child: _PlayerGlassLayerScope(
                            glassOn: glassOn,
                            visibilityAnimation: _controlsOpacity,
                            quality: glassQuality,
                            settings: glassSettings,
                            shadows: _glassShadows,
                            // Strictly below the 12dp gap so controls stay
                            // cleanly separated at rest, and fuse smoothly
                            // when inflated or stretched toward the scrub bar.
                            blendAmount: 11.0,
                            clipExpansion: const EdgeInsets.all(26),
                            child: Row(
                              children: [
                                _PlayerGlassCircleButton(
                                  glassOn: glassOn,
                                  visibilityAnimation: _controlsOpacity,
                                  quality: glassQuality,
                                  settings: glassSettings,
                                  shadows: _glassShadows,
                                  stretchSettings: _buttonStretchSettings,
                                  useOwnLayer: false,
                                  size: 52,
                                  semanticLabel: '播放或暂停',
                                  onPressed: _togglePlayPause,
                                  icon: ValueListenableBuilder<
                                      VideoPlayerValue>(
                                    valueListenable: ctrl,
                                    builder: (_, value, _) => GlyphIcon(
                                      value.isPlaying
                                          ? AppGlyphs.pause
                                          : AppGlyphs.play,
                                      size: 20,
                                      color: const Color(0xFFFFFFFF),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: _PlayerGlassScrubCapsule(
                                    glassOn: glassOn,
                                    visibilityAnimation: _controlsOpacity,
                                    quality: glassQuality,
                                    shadows: _glassShadows,
                                    height: 52,
                                    controller: ctrl,
                                    scrubbing: _scrubbing,
                                    scrubValue: _scrubValue,
                                    onTap: _onScrubTap,
                                    onStart: _onScrubStart,
                                    onUpdate: _onScrubUpdate,
                                    onEnd: _onScrubEnd,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                _PlayerGlassCircleButton(
                                  glassOn: glassOn,
                                  visibilityAnimation: _controlsOpacity,
                                  quality: glassQuality,
                                  settings: glassSettings,
                                  shadows: _glassShadows,
                                  stretchSettings: _buttonStretchSettings,
                                  useOwnLayer: false,
                                  size: 52,
                                  semanticLabel: _muted ? '取消静音' : '静音',
                                  onPressed: _toggleMute,
                                  icon: _MuteIcon(muted: _muted, size: 22),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Absorbs accidental drags on toolbar empty space so dragging over the top or
/// bottom bars never pans the video or starts CardPageRoute's drag-back swipe.
class _BarDragGuard extends StatelessWidget {
  const _BarDragGuard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (_) {},
      onHorizontalDragUpdate: (_) {},
      onVerticalDragStart: (_) {},
      onVerticalDragUpdate: (_) {},
      child: child,
    );
  }
}

/// Shared glass layer that drives pure fade-in/fade-out via
/// [lgw.LiquidGlassSettings.visibility] (no slide, scale, or blur pop) while
/// preserving SDF-matched depth shadows even in dark appearance.
class _PlayerGlassLayerScope extends StatelessWidget {
  const _PlayerGlassLayerScope({
    required this.glassOn,
    required this.visibilityAnimation,
    required this.quality,
    required this.settings,
    required this.shadows,
    required this.blendAmount,
    required this.clipExpansion,
    required this.child,
  });

  final bool glassOn;
  final Animation<double> visibilityAnimation;
  final lgw.GlassQuality quality;
  final lgw.LiquidGlassSettings settings;
  final List<BoxShadow> shadows;
  final double blendAmount;
  final EdgeInsets clipExpansion;
  final Widget child;

  static bool get _canUseImpeller => ui.ImageFilter.isShaderFilterSupported;

  @override
  Widget build(BuildContext context) {
    if (!glassOn) {
      return FadeTransition(opacity: visibilityAnimation, child: child);
    }
    final useFullRenderer =
        _canUseImpeller && quality == lgw.GlassQuality.premium;

    return AnimatedBuilder(
      animation: visibilityAnimation,
      child: child,
      builder: (_, child) {
        final t = visibilityAnimation.value.clamp(0.0, 1.0);
        final fadedSettings = t >= 1.0
            ? settings
            : settings.copyWith(visibility: t);

        final scopeTree = lgw.GlassIsolationScope(
          isolated: false,
          child: lgw.InheritedLiquidGlass(
            settings: fadedSettings,
            quality: quality,
            isBlurProvidedByAncestor: false,
            hasExplicitSettings: true,
            hasExplicitQuality: true,
            child: (useFullRenderer && blendAmount > 0)
                ? lgw.LiquidGlassBlendGroup(
                    blend: blendAmount,
                    child: child!,
                  )
                : child!,
          ),
        );
        if (!useFullRenderer) {
          return scopeTree;
        }
        return lgw.LiquidGlassLayer(
          settings: fadedSettings,
          shadows: shadows,
          clipExpansion: clipExpansion,
          child: scopeTree,
        );
      },
    );
  }
}

List<BoxShadow> _scaleShadows(List<BoxShadow> shadows, double opacity) {
  if (opacity <= 0.001) return const [];
  if (opacity >= 0.999) return shadows;
  return [
    for (final s in shadows)
      s.copyWith(color: s.color.withValues(alpha: s.color.a * opacity)),
  ];
}

class _PlayerGlassCircleButton extends StatelessWidget {
  const _PlayerGlassCircleButton({
    required this.glassOn,
    required this.visibilityAnimation,
    required this.quality,
    required this.settings,
    required this.shadows,
    required this.stretchSettings,
    required this.useOwnLayer,
    required this.size,
    required this.onPressed,
    required this.icon,
    this.semanticLabel,
  });

  final bool glassOn;
  final Animation<double> visibilityAnimation;
  final lgw.GlassQuality quality;
  final lgw.LiquidGlassSettings settings;
  final List<BoxShadow> shadows;
  final lgw.AnchorStretchSettings stretchSettings;
  final bool useOwnLayer;
  final double size;
  final VoidCallback onPressed;
  final Widget icon;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (!glassOn) {
      final radius = BorderRadius.circular(size / 2);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: const Color(0xA61C1C1E),
            shadows: shadows,
            shape: RoundedSuperellipseBorder(
              borderRadius: radius,
              side: const BorderSide(color: Color(0x38FFFFFF), width: 0.7),
            ),
          ),
          child: SizedBox(
            width: size,
            height: size,
            child: Center(child: icon),
          ),
        ),
      );
    }

    final needsFallbackShadow =
        !ui.ImageFilter.isShaderFilterSupported ||
        quality != lgw.GlassQuality.premium;

    // Use GlassButton.custom with glowRadius: 0 and ambientBaseLight: 0 so
    // pressing/fusing inside LiquidGlassBlendGroup never stamps an individual
    // clipped white circle or milky fog over the liquid neck; cap press
    // inflation at 1.16x so the icon stays sharp when enlarged.
    // Use LiquidOval so dragging in any direction stretches into a true smooth
    // ellipse (never a flat-sided rounded rectangle); tool/patch_liquid_glass_sdf.dart
    // fixes upstream sdfEllipse's (0,0) clamp so the center has zero pinhole dot.
    final button = lgw.GlassButton.custom(
      onTap: onPressed,
      width: size,
      height: size,
      useOwnLayer: useOwnLayer,
      quality: quality,
      settings: useOwnLayer ? settings : null,
      shape: const lgw.LiquidOval(),
      interactionScale: 1.16,
      glowRadius: 0.0,
      ambientBaseLight: 0.0,
      anchorStretchSettings: stretchSettings,
      label: semanticLabel ?? '',
      child: Center(child: icon),
    );

    if (!needsFallbackShadow) return button;
    return AnimatedBuilder(
      animation: visibilityAnimation,
      child: button,
      builder: (_, child) => DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: _scaleShadows(shadows, visibilityAnimation.value),
        ),
        child: child,
      ),
    );
  }
}

class _PlayerGlassScrubCapsule extends StatelessWidget {
  const _PlayerGlassScrubCapsule({
    required this.glassOn,
    required this.visibilityAnimation,
    required this.quality,
    required this.shadows,
    required this.height,
    required this.controller,
    required this.scrubbing,
    required this.scrubValue,
    required this.onTap,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  final bool glassOn;
  final Animation<double> visibilityAnimation;
  final lgw.GlassQuality quality;
  final List<BoxShadow> shadows;
  final double height;
  final VideoPlayerController controller;
  final bool scrubbing;
  final double scrubValue;
  final ValueChanged<double> onTap;
  final ValueChanged<double> onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final content = ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final durationMs = value.duration.inMilliseconds;
        final progress = scrubbing
            ? scrubValue
            : durationMs > 0
            ? (value.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
            : 0.0;
        final shownPos = scrubbing
            ? Duration(milliseconds: (scrubValue * durationMs).round())
            : value.position;
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _LiveScrubBar(
              value: progress,
              active: scrubbing,
              onTap: onTap,
              onStart: onStart,
              onUpdate: onUpdate,
              onEnd: onEnd,
            ),
            const SizedBox(height: 1),
            Row(
              children: [
                Text(
                  formatDuration(shownPos),
                  style: AppTextStyle.caption2.of(context).copyWith(
                    color: const Color(0xF0FFFFFF),
                    shadows: const [
                      Shadow(color: Color(0x66000000), blurRadius: 4),
                    ],
                    fontFeatures: const [ui.FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                Text(
                  formatDuration(value.duration),
                  style: AppTextStyle.caption2.of(context).copyWith(
                    color: const Color(0xCCFFFFFF),
                    shadows: const [
                      Shadow(color: Color(0x66000000), blurRadius: 4),
                    ],
                    fontFeatures: const [ui.FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );

    if (!glassOn) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: scrubbing
              ? const Color(0xC228282C)
              : const Color(0xA61C1C1E),
          shadows: shadows,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(height / 2),
            side: const BorderSide(color: Color(0x38FFFFFF), width: 0.7),
          ),
        ),
        child: SizedBox(
          height: height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(child: content),
          ),
        ),
      );
    }

    final needsFallbackShadow =
        !ui.ImageFilter.isShaderFilterSupported ||
        quality != lgw.GlassQuality.premium;

    Widget capsule = lgw.GlassContainer(
      height: height,
      useOwnLayer: false,
      quality: quality,
      shape: const lgw.LiquidRoundedSuperellipse(
        borderRadius: lgw.GlassDefaults.capsuleRadius,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      alignment: Alignment.center,
      glowIntensity: scrubbing ? 0.28 : 0.0,
      child: content,
    );

    if (needsFallbackShadow) {
      capsule = AnimatedBuilder(
        animation: visibilityAnimation,
        child: capsule,
        builder: (_, child) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(height / 2),
            boxShadow: _scaleShadows(shadows, visibilityAnimation.value),
          ),
          child: child,
        ),
      );
    }

    return AnimatedScale(
      scale: scrubbing ? 1.015 : 1.0,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      child: capsule,
    );
  }
}

class _MuteIcon extends StatelessWidget {
  const _MuteIcon({required this.muted, required this.size});

  final bool muted;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (!muted) {
      return GlyphIcon(
        AppGlyphs.volume,
        size: size,
        color: const Color(0xFFFFFFFF),
      );
    }
    return CustomPaint(
      size: Size.square(size),
      painter: const _MuteSlashPainter(),
    );
  }
}

class _MuteSlashPainter extends CustomPainter {
  const _MuteSlashPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / Glyph.size;
    canvas.save();
    canvas.scale(scale);
    canvas.saveLayer(const Rect.fromLTWH(0, 0, Glyph.size, Glyph.size), Paint());

    final speakerPath = Path()
      ..moveTo(4.5, 9.5)
      ..lineTo(8.5, 9.5)
      ..lineTo(13.5, 5.5)
      ..lineTo(13.5, 18.5)
      ..lineTo(8.5, 14.5)
      ..lineTo(4.5, 14.5)
      ..close();
    canvas.drawPath(
      speakerPath,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.9
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    canvas.drawLine(
      const Offset(4.2, 4.2),
      const Offset(19.8, 19.8),
      Paint()
        ..blendMode = BlendMode.clear
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.2
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      const Offset(4.2, 4.2),
      const Offset(19.8, 19.8),
      Paint()
        ..color = const Color(0xFFFF453A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.3
        ..strokeCap = StrokeCap.round,
    );

    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MuteSlashPainter oldDelegate) => false;
}

class _LiveScrubBar extends StatelessWidget {
  const _LiveScrubBar({
    required this.value,
    required this.active,
    required this.onTap,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  final double value;
  final bool active;
  final ValueChanged<double> onTap;
  final ValueChanged<double> onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;

  double _fraction(double dx, double width) =>
      width <= 0 ? 0.0 : (dx / width).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    final trackH = active ? 8.0 : 5.0;
    final thumbSize = active ? 22.0 : 14.0;

    return SizedBox(
      height: 24,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final clamped = value.clamp(0.0, 1.0);
          final thumbLeft =
              (clamped * (w - thumbSize)).clamp(0.0, w - thumbSize);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => onTap(_fraction(d.localPosition.dx, w)),
            onHorizontalDragStart: (d) =>
                onStart(_fraction(d.localPosition.dx, w)),
            onHorizontalDragUpdate: (d) =>
                onUpdate(_fraction(d.localPosition.dx, w)),
            onHorizontalDragEnd: (_) => onEnd(),
            onHorizontalDragCancel: onEnd,
            child: Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  height: trackH,
                  decoration: const ShapeDecoration(
                    color: Color(0x4DFFFFFF),
                    shape: AppShape.full,
                  ),
                ),
                AnimatedPositioned(
                  duration: active
                      ? Duration.zero
                      : const Duration(milliseconds: 80),
                  left: 0,
                  width: (thumbLeft + thumbSize / 2).clamp(trackH, w),
                  height: trackH,
                  child: const DecoratedBox(
                    decoration: ShapeDecoration(
                      color: Color(0xFFFFFFFF),
                      shape: AppShape.full,
                    ),
                  ),
                ),
                AnimatedPositioned(
                  duration: active
                      ? Duration.zero
                      : const Duration(milliseconds: 80),
                  left: thumbLeft,
                  width: thumbSize,
                  height: thumbSize,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: active
                          ? const Color(0xCCFFFFFF)
                          : const Color(0xFFFFFFFF),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(thumbSize / 2),
                        side: active
                            ? const BorderSide(
                                color: Color(0xFFFFFFFF),
                                width: 1.4,
                              )
                            : BorderSide.none,
                      ),
                      shadows: const [
                        BoxShadow(
                          color: Color(0x66000000),
                          blurRadius: 8,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
