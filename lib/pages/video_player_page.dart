import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:open_filex/open_filex.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../icons.dart';
import '../utils/formatters.dart';

/// Loads and caches the real-time optical refraction Liquid Glass shader used
/// over live Android [TextureLayer] video (which prism_ui's replay host skips).
class _LiveGlassShaderCache {
  static Future<ui.FragmentProgram?>? _future;
  static ui.FragmentProgram? program;

  static Future<ui.FragmentProgram?> load() {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      return Future.value(null);
    }
    return _future ??= ui.FragmentProgram.fromAsset(
      'shaders/live_liquid_glass.frag',
    ).then<ui.FragmentProgram?>((p) {
      program = p;
      return p;
    }).catchError((_) => null);
  }
}

class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.filePath,
    required this.title,
    this.subtitle = '',
    this.thumbPath = '',
    this.onOpenExternal,
    this.onShare,
  });

  final String filePath;
  final String title;
  final String subtitle;
  final String thumbPath;
  final VoidCallback? onOpenExternal;
  final VoidCallback? onShare;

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
  bool _orientationChanged = false;
  bool _playerInitStarted = false;
  Orientation? _lastOrientation;
  Animation<double>? _routeAnim;
  ui.FragmentProgram? _glassProgram;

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
    _glassProgram = _LiveGlassShaderCache.program;
    if (_glassProgram == null) {
      _LiveGlassShaderCache.load().then((p) {
        if (mounted && p != null) {
          setState(() => _glassProgram = p);
        }
      });
    }
    _controlsAnim = AnimationController(
      vsync: this,
      value: 1.0,
      duration: const Duration(milliseconds: 220),
    );
    _controlsOpacity = CurvedAnimation(
      parent: _controlsAnim,
      curve: Curves.easeOutCubic,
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

    // Track route animation so every glass pane repaints with its real
    // settled global screen rect after CardPageRoute finishes sliding in.
    final anim = ModalRoute.of(context)?.animation;
    if (anim != null && anim != _routeAnim) {
      _routeAnim?.removeStatusListener(_onRouteAnimStatus);
      _routeAnim = anim;
      anim.addStatusListener(_onRouteAnimStatus);
    }

    if (!_playerInitStarted) {
      if (anim == null || anim.status == AnimationStatus.completed) {
        _playerInitStarted = true;
        _initPlayer();
      }
    }
  }

  void _onRouteAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_playerInitStarted) {
      _playerInitStarted = true;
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
      await ctrl.setLooping(true);
      await ctrl.play();
      if (mounted) {
        setState(() => _controller = ctrl);
      } else {
        ctrl.dispose();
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
    if (!LiquidGlassScope.of(context)) {
      _controlsAnim.value = next ? 1.0 : 0.0;
    } else if (next) {
      _controlsAnim.forward();
    } else {
      _controlsAnim.reverse();
    }
  }

  void _togglePlayPause() {
    final ctrl = _controller;
    if (ctrl == null) return;
    if (ctrl.value.isPlaying) {
      ctrl.pause();
    } else {
      ctrl.play();
    }
  }

  void _toggleMute() {
    final ctrl = _controller;
    if (ctrl == null) return;
    setState(() => _muted = !_muted);
    ctrl.setVolume(_muted ? 0 : 1);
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
  }

  void _onScrubUpdate(double v) {
    final ctrl = _controller;
    if (ctrl == null) return;
    setState(() => _scrubValue = v);
    final ms = (v * ctrl.value.duration.inMilliseconds).round();
    ctrl.seekTo(Duration(milliseconds: ms));
  }

  void _onScrubEnd() {
    final ctrl = _controller;
    setState(() => _scrubbing = false);
    if (ctrl != null && _wasPlayingBeforeScrub) ctrl.play();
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

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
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
                                        cacheWidth: 720,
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

            // Top floating toolbar with true real-time optical refraction glass.
            // Fade each glass pane directly (no outer OpacityLayer) so
            // BackdropFilter stays live throughout the show/hide animation.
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
                          _LiveGlassCircleButton(
                            program: _glassProgram,
                            glassOn: glassOn,
                            ultra: ultra,
                            size: 44,
                            controlsOpacity: _controlsOpacity,
                            onPressed: () => Navigator.of(context).pop(),
                            child: const GlyphIcon(
                              Glyphs.chevronBack,
                              size: 20,
                              color: Color(0xFFFFFFFF),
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
                          _LiveGlassActionGroup(
                            program: _glassProgram,
                            glassOn: glassOn,
                            ultra: ultra,
                            height: 44,
                            controlsOpacity: _controlsOpacity,
                            actions: [
                              (
                                onPressed: _toggleOrientation,
                                icon: GlyphIcon(
                                  isLandscape
                                      ? AppGlyphs.toPortrait
                                      : AppGlyphs.toLandscape,
                                  size: 19,
                                  color: const Color(0xFFFFFFFF),
                                ),
                              ),
                              (
                                onPressed:
                                    widget.onShare ??
                                    () => SharePlus.instance.share(
                                      ShareParams(
                                        files: [XFile(widget.filePath)],
                                      ),
                                    ),
                                icon: const GlyphIcon(
                                  AppGlyphs.share,
                                  size: 19,
                                  color: Color(0xFFFFFFFF),
                                ),
                              ),
                              (
                                onPressed:
                                    widget.onOpenExternal ??
                                    () => OpenFilex.open(widget.filePath),
                                icon: const GlyphIcon(
                                  AppGlyphs.folder,
                                  size: 19,
                                  color: Color(0xFFFFFFFF),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Bottom floating playback bar (direct glass fade, no OpacityLayer)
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
                        child: Row(
                          children: [
                            _LiveGlassCircleButton(
                              program: _glassProgram,
                              glassOn: glassOn,
                              ultra: ultra,
                              size: 52,
                              controlsOpacity: _controlsOpacity,
                              onPressed: _togglePlayPause,
                              child: ValueListenableBuilder<VideoPlayerValue>(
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
                            const SizedBox(width: 10),
                            Expanded(
                              child: _LiveGlassScrubCapsule(
                                program: _glassProgram,
                                glassOn: glassOn,
                                ultra: ultra,
                                height: 52,
                                controlsOpacity: _controlsOpacity,
                                controller: ctrl,
                                scrubbing: _scrubbing,
                                scrubValue: _scrubValue,
                                onStart: _onScrubStart,
                                onUpdate: _onScrubUpdate,
                                onEnd: _onScrubEnd,
                              ),
                            ),
                            const SizedBox(width: 10),
                            _LiveGlassCircleButton(
                              program: _glassProgram,
                              glassOn: glassOn,
                              ultra: ultra,
                              size: 52,
                              controlsOpacity: _controlsOpacity,
                              onPressed: _toggleMute,
                              child: _MuteIcon(muted: _muted, size: 22),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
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

/// Renders true optical refraction Liquid Glass over live Android [TextureLayer]
/// video using [ui.ImageFilter.shader] with circular bevel warping, chromatic
/// dispersion (Ultra), adaptive contrast tint, subtle specular rim, inner tap
/// highlight, and direct premultiplied fading (no offscreen OpacityLayer).
class _LiveGlassPane extends StatefulWidget {
  const _LiveGlassPane({
    required this.program,
    required this.glassOn,
    required this.ultra,
    required this.height,
    required this.controlsOpacity,
    required this.child,
    this.width,
    this.pressed = false,
    this.glowCenter = const Offset(0.5, 0.5),
    this.padding = EdgeInsets.zero,
  });

  final ui.FragmentProgram? program;
  final bool glassOn;
  final bool ultra;
  final double height;
  final Animation<double> controlsOpacity;
  final double? width;
  final bool pressed;
  final Offset glowCenter;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  State<_LiveGlassPane> createState() => _LiveGlassPaneState();
}

class _LiveGlassPaneState extends State<_LiveGlassPane>
    with SingleTickerProviderStateMixin {
  ui.FragmentShader? _shader;
  ui.FragmentProgram? _shaderProgram;
  late final AnimationController _glowAnim;
  bool _pendingRelease = false;

  @override
  void initState() {
    super.initState();
    _glowAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 90),
      reverseDuration: const Duration(milliseconds: 260),
      value: widget.pressed ? 1.0 : 0.0,
    )..addStatusListener(_onGlowStatus);
    _ensureShader();
  }

  void _onGlowStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        _pendingRelease &&
        !widget.pressed &&
        mounted) {
      _pendingRelease = false;
      _glowAnim.reverse();
    }
  }

  void _ensureShader() {
    final p = widget.program;
    if (p == _shaderProgram) return;
    _shader?.dispose();
    _shader = p?.fragmentShader();
    _shaderProgram = p;
  }

  @override
  void didUpdateWidget(covariant _LiveGlassPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ensureShader();
    if (widget.pressed != oldWidget.pressed) {
      if (!widget.glassOn) {
        _pendingRelease = false;
        _glowAnim.value = widget.pressed ? 1.0 : 0.0;
      } else if (widget.pressed) {
        _pendingRelease = false;
        _glowAnim.forward();
      } else if (_glowAnim.value < 0.85) {
        // Ensure quick taps still pulse visibly before fading out.
        _pendingRelease = true;
        _glowAnim.forward();
      } else {
        _pendingRelease = false;
        _glowAnim.reverse();
      }
    }
  }

  @override
  void dispose() {
    _glowAnim.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.height / 2);
    final inner = SizedBox(
      width: widget.width,
      height: widget.height,
      child: Padding(
        padding: widget.padding,
        child: Center(
          child: FadeTransition(
            opacity: widget.controlsOpacity,
            child: widget.child,
          ),
        ),
      ),
    );

    if (!widget.glassOn) {
      return FadeTransition(
        opacity: widget.controlsOpacity,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: widget.pressed
                ? const Color(0xC228282C)
                : const Color(0xA61C1C1E),
            shape: RoundedSuperellipseBorder(
              borderRadius: radius,
              side: const BorderSide(color: Color(0x33FFFFFF), width: 0.7),
            ),
          ),
          child: SizedBox(
            width: widget.width,
            height: widget.height,
            child: Padding(
              padding: widget.padding,
              child: Center(child: widget.child),
            ),
          ),
        ),
      );
    }

    final shader = _shader;
    if (shader == null) {
      return FadeTransition(
        opacity: widget.controlsOpacity,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: RoundedSuperellipseBorder(borderRadius: radius),
            shadows: const [
              BoxShadow(
                color: Color(0x38000000),
                blurRadius: 16,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(
                sigmaX: widget.ultra ? 2.5 : 8.0,
                sigmaY: widget.ultra ? 2.5 : 8.0,
                tileMode: ui.TileMode.clamp,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0x2E141418),
                  border: Border.all(color: const Color(0x52FFFFFF), width: 0.8),
                  borderRadius: radius,
                ),
                child: SizedBox(
                  width: widget.width,
                  height: widget.height,
                  child: Padding(
                    padding: widget.padding,
                    child: Center(child: widget.child),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final ultra = widget.ultra;
    // Slot 0 & 1 are reserved for auto-bound vec2 uSize.
    // Slots 14..17 (uPaneRect), 20 (glow strength), and 21 (uOpacity) are
    // updated directly inside _RenderLiveGlass.paint() for zero-lag frames.
    shader
      ..setFloat(2, dpr)
      ..setFloat(3, ultra ? 15.0 : 12.0) // uBevel
      ..setFloat(4, ultra ? 20.0 : 7.0) // uRefraction
      ..setFloat(5, ultra ? 2.4 : 0.0) // uDispersion (Ultra only)
      ..setFloat(6, ultra ? 0.0 : 3.0) // uBlur (Ultra crystal clear!)
      ..setFloat(7, ultra ? 1.9 : 1.35) // uSaturation
      ..setFloat(8, ultra ? 1.03 : 1.0) // uBrightness
      // uTint: ultra-clear neutral crystal glass
      ..setFloat(9, 0.05)
      ..setFloat(10, 0.05)
      ..setFloat(11, 0.08)
      ..setFloat(12, ultra ? 0.14 : 0.22)
      ..setFloat(13, ultra ? 0.26 : 0.20) // uRim (subtle hairline)
      ..setFloat(18, widget.glowCenter.dx.clamp(0.0, 1.0))
      ..setFloat(19, widget.glowCenter.dy.clamp(0.0, 1.0));
    return AnimatedBuilder(
      animation: widget.controlsOpacity,
      child: _LiveGlassShaderBox(
        shader: shader,
        radius: widget.height / 2,
        revision: Object.hash(ultra, dpr, widget.glowCenter),
        opacity: widget.controlsOpacity,
        glow: _glowAnim,
        repaint: ModalRoute.of(context)?.animation,
        child: inner,
      ),
      builder: (_, child) => DecoratedBox(
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(borderRadius: radius),
          shadows: [
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, 0.24 * widget.controlsOpacity.value),
              blurRadius: 18,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}

class _LiveGlassShaderBox extends SingleChildRenderObjectWidget {
  const _LiveGlassShaderBox({
    required this.shader,
    required this.radius,
    required this.revision,
    required this.opacity,
    required this.glow,
    required this.repaint,
    required super.child,
  });

  final ui.FragmentShader shader;
  final double radius;
  final int revision;
  final Animation<double> opacity;
  final Animation<double> glow;
  final Listenable? repaint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderLiveGlass(
    shader: shader,
    radius: radius,
    revision: revision,
    opacity: opacity,
    glow: glow,
    repaint: repaint,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiveGlass renderObject,
  ) {
    renderObject
      ..shader = shader
      ..radius = radius
      ..revision = revision
      ..opacity = opacity
      ..glow = glow
      ..repaint = repaint;
  }
}

class _RenderLiveGlass extends RenderProxyBox {
  _RenderLiveGlass({
    required this._shader,
    required this._radius,
    required this._revision,
    required this._opacity,
    required this._glow,
    this._repaint,
  });

  ui.FragmentShader _shader;
  set shader(ui.FragmentShader value) {
    if (identical(_shader, value)) return;
    _shader = value;
    markNeedsPaint();
  }

  double _radius;
  set radius(double value) {
    if (_radius == value) return;
    _radius = value;
    markNeedsPaint();
  }

  int _revision;
  set revision(int value) {
    if (_revision == value) return;
    _revision = value;
    markNeedsPaint();
  }

  Animation<double> _opacity;
  set opacity(Animation<double> value) {
    if (identical(_opacity, value)) return;
    if (attached) {
      _opacity.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _opacity = value;
    markNeedsPaint();
  }

  Animation<double> _glow;
  set glow(Animation<double> value) {
    if (identical(_glow, value)) return;
    if (attached) {
      _glow.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _glow = value;
    markNeedsPaint();
  }

  Listenable? _repaint;
  set repaint(Listenable? value) {
    if (identical(_repaint, value)) return;
    if (attached) {
      _repaint?.removeListener(markNeedsPaint);
      value?.addListener(markNeedsPaint);
    }
    _repaint = value;
    markNeedsPaint();
  }

  VoidCallback? _unfollowPress;
  final _clipLayer = LayerHandle<ClipRRectLayer>();

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _opacity.addListener(markNeedsPaint);
    _glow.addListener(markNeedsPaint);
    _repaint?.addListener(markNeedsPaint);
    _unfollowPress = ElasticPress.followPresses(this, markNeedsPaint);
  }

  @override
  void detach() {
    _unfollowPress?.call();
    _unfollowPress = null;
    _opacity.removeListener(markNeedsPaint);
    _glow.removeListener(markNeedsPaint);
    _repaint?.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    final op = _opacity.value.clamp(0.0, 1.0);
    if (op <= 0.005) {
      _clipLayer.layer = null;
      return;
    }
    final tl = localToGlobal(Offset.zero);
    final br = localToGlobal(size.bottomRight(Offset.zero));
    final rect = Rect.fromPoints(tl, br);
    final glowStrength = Curves.easeOutCubic.transform(_glow.value.clamp(0.0, 1.0));
    _shader
      ..setFloat(14, rect.left)
      ..setFloat(15, rect.top)
      ..setFloat(16, math.max(rect.width, 1.0))
      ..setFloat(17, math.max(rect.height, 1.0))
      ..setFloat(20, glowStrength)
      ..setFloat(21, op);

    final filter = ui.ImageFilter.shader(
      _shader,
      filterQuality: FilterQuality.medium,
    );
    _clipLayer.layer = context.pushClipRRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(_radius)),
      (ctx, off) {
        ctx.pushLayer(
          BackdropFilterLayer(filter: filter),
          (innerCtx, innerOff) {
            if (child != null) {
              innerCtx.paintChild(child!, innerOff);
            }
          },
          off,
        );
      },
      oldLayer: _clipLayer.layer,
    );
  }
}

class _LiveGlassCircleButton extends StatefulWidget {
  const _LiveGlassCircleButton({
    required this.program,
    required this.glassOn,
    required this.ultra,
    required this.size,
    required this.controlsOpacity,
    required this.onPressed,
    required this.child,
  });

  final ui.FragmentProgram? program;
  final bool glassOn;
  final bool ultra;
  final double size;
  final Animation<double> controlsOpacity;
  final VoidCallback onPressed;
  final Widget child;

  @override
  State<_LiveGlassCircleButton> createState() => _LiveGlassCircleButtonState();
}

class _LiveGlassCircleButtonState extends State<_LiveGlassCircleButton> {
  int? _pointer;
  Offset _glowCenter = const Offset(0.5, 0.5);

  void _track(Offset local) {
    final s = widget.size;
    if (s <= 0) return;
    _glowCenter = Offset(
      (local.dx / s).clamp(0.0, 1.0),
      (local.dy / s).clamp(0.0, 1.0),
    );
  }

  @override
  void deactivate() {
    _pointer = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    return ElasticPress(
      enabled: widget.glassOn,
      maxPull: 0.001,
      maxGrowth: 3.5,
      child: Listener(
        onPointerDown: (e) {
          if (_pointer == null) {
            setState(() {
              _pointer = e.pointer;
              _track(e.localPosition);
            });
          }
        },
        onPointerMove: (e) {
          if (_pointer == e.pointer) {
            setState(() => _track(e.localPosition));
          }
        },
        onPointerUp: (e) {
          if (_pointer == e.pointer) setState(() => _pointer = null);
        },
        onPointerCancel: (e) {
          if (_pointer == e.pointer) setState(() => _pointer = null);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            widget.onPressed();
          },
          child: _LiveGlassPane(
            program: widget.program,
            glassOn: widget.glassOn,
            ultra: widget.ultra,
            width: widget.size,
            height: widget.size,
            controlsOpacity: widget.controlsOpacity,
            pressed: _pointer != null,
            glowCenter: _glowCenter,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

typedef _CapsuleAction = ({VoidCallback onPressed, Widget icon});

class _LiveGlassActionGroup extends StatefulWidget {
  const _LiveGlassActionGroup({
    required this.program,
    required this.glassOn,
    required this.ultra,
    required this.height,
    required this.controlsOpacity,
    required this.actions,
  });

  final ui.FragmentProgram? program;
  final bool glassOn;
  final bool ultra;
  final double height;
  final Animation<double> controlsOpacity;
  final List<_CapsuleAction> actions;

  @override
  State<_LiveGlassActionGroup> createState() => _LiveGlassActionGroupState();
}

class _LiveGlassActionGroupState extends State<_LiveGlassActionGroup> {
  int? _pointer;
  Offset _glowCenter = const Offset(0.5, 0.5);

  void _track(Offset local) {
    final totalW = widget.actions.length * 41.0 +
        (widget.actions.length - 1) * 0.6 +
        8.0;
    if (totalW <= 0 || widget.height <= 0) return;
    _glowCenter = Offset(
      (local.dx / totalW).clamp(0.0, 1.0),
      (local.dy / widget.height).clamp(0.0, 1.0),
    );
  }

  @override
  void deactivate() {
    _pointer = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    return ElasticPress(
      enabled: widget.glassOn,
      maxPull: 0.001,
      maxGrowth: 3.5,
      child: Listener(
        onPointerDown: (e) {
          if (_pointer == null) {
            setState(() {
              _pointer = e.pointer;
              _track(e.localPosition);
            });
          }
        },
        onPointerMove: (e) {
          if (_pointer == e.pointer) {
            setState(() => _track(e.localPosition));
          }
        },
        onPointerUp: (e) {
          if (_pointer == e.pointer) setState(() => _pointer = null);
        },
        onPointerCancel: (e) {
          if (_pointer == e.pointer) setState(() => _pointer = null);
        },
        child: _LiveGlassPane(
          program: widget.program,
          glassOn: widget.glassOn,
          ultra: widget.ultra,
          height: widget.height,
          controlsOpacity: widget.controlsOpacity,
          pressed: _pointer != null,
          glowCenter: _glowCenter,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.actions.length; i++) ...[
                if (i > 0)
                  Container(
                    width: 0.6,
                    height: 18,
                    color: const Color(0x38FFFFFF),
                  ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    widget.actions[i].onPressed();
                  },
                  child: SizedBox(
                    width: 41,
                    height: widget.height,
                    child: Center(child: widget.actions[i].icon),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveGlassScrubCapsule extends StatefulWidget {
  const _LiveGlassScrubCapsule({
    required this.program,
    required this.glassOn,
    required this.ultra,
    required this.height,
    required this.controlsOpacity,
    required this.controller,
    required this.scrubbing,
    required this.scrubValue,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  final ui.FragmentProgram? program;
  final bool glassOn;
  final bool ultra;
  final double height;
  final Animation<double> controlsOpacity;
  final VideoPlayerController controller;
  final bool scrubbing;
  final double scrubValue;
  final ValueChanged<double> onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;

  @override
  State<_LiveGlassScrubCapsule> createState() => _LiveGlassScrubCapsuleState();
}

class _LiveGlassScrubCapsuleState extends State<_LiveGlassScrubCapsule> {
  final _boxKey = GlobalKey();
  int? _pointer;
  Offset _glowCenter = const Offset(0.5, 0.5);

  void _track(Offset local) {
    final box = _boxKey.currentContext?.findRenderObject() as RenderBox?;
    final size = box?.size;
    if (size == null || size.width <= 0 || size.height <= 0) return;
    _glowCenter = Offset(
      (local.dx / size.width).clamp(0.0, 1.0),
      (local.dy / size.height).clamp(0.0, 1.0),
    );
  }

  @override
  void deactivate() {
    _pointer = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    return ElasticPress(
      enabled: widget.glassOn,
      maxPull: 0.001,
      maxGrowth: 3.5,
      child: Listener(
        onPointerDown: (e) {
          if (_pointer == null) {
            setState(() {
              _pointer = e.pointer;
              _track(e.localPosition);
            });
          }
        },
        onPointerMove: (e) {
          if (_pointer == e.pointer) {
            setState(() => _track(e.localPosition));
          }
        },
        onPointerUp: (e) {
          if (_pointer == e.pointer) setState(() => _pointer = null);
        },
        onPointerCancel: (e) {
          if (_pointer == e.pointer) setState(() => _pointer = null);
        },
        child: KeyedSubtree(
          key: _boxKey,
          child: _LiveGlassPane(
            program: widget.program,
            glassOn: widget.glassOn,
            ultra: widget.ultra,
            height: widget.height,
            controlsOpacity: widget.controlsOpacity,
            pressed: _pointer != null || widget.scrubbing,
            glowCenter: _glowCenter,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: widget.controller,
              builder: (context, value, _) {
                final durationMs = value.duration.inMilliseconds;
                final progress = widget.scrubbing
                    ? widget.scrubValue
                    : durationMs > 0
                    ? (value.position.inMilliseconds / durationMs).clamp(
                        0.0,
                        1.0,
                      )
                    : 0.0;
                final shownPos = widget.scrubbing
                    ? Duration(
                        milliseconds: (widget.scrubValue * durationMs).round(),
                      )
                    : value.position;
                return Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _LiveScrubBar(
                      value: progress,
                      active: widget.scrubbing,
                      onStart: widget.onStart,
                      onUpdate: widget.onUpdate,
                      onEnd: widget.onEnd,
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
                            fontFeatures: const [
                              ui.FontFeature.tabularFigures(),
                            ],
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
                            fontFeatures: const [
                              ui.FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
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
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  final double value;
  final bool active;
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
          final thumbLeft = (clamped * (w - thumbSize)).clamp(0.0, w - thumbSize);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => onStart(_fraction(d.localPosition.dx, w)),
            onTapUp: (_) => onEnd(),
            onTapCancel: onEnd,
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
