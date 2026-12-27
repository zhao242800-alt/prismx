import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

enum PrismGlassTone { regular, primary, destructive }

/// Wraps neighboring [PrismGlassButton] / [PrismGlassIconButton] widgets in
/// prism_ui's [GooSurface] so adjacent glass pills optically fuse together and
/// flow dynamically when pressed or dragged.
class PrismGlassGooGroup extends StatelessWidget {
  const PrismGlassGooGroup({
    super.key,
    required this.children,
    this.spacing = 10,
  });

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    return GooSurface(
      glass: glass ? LiquidGlassStyle.regular(cs) : null,
      color: cs.surfaceContainerHigh,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: spacing,
        children: children,
      ),
    );
  }
}

class PrismGlassButton extends StatelessWidget {
  const PrismGlassButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.tone = PrismGlassTone.regular,
    this.compact = false,
    this.absorbDrag = true,
  });

  final String label;
  final VoidCallback? onPressed;
  final Glyph? icon;
  final PrismGlassTone tone;
  final bool compact;

  /// Claims horizontal/vertical drag gestures so pulling on an [ElasticPress]
  /// button stretches/fuses the liquid glass without scrolling the page.
  final bool absorbDrag;

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    final inGoo = GooSurface.of(context);
    final enabled = onPressed != null;

    final Color? tintColor = switch (tone) {
      PrismGlassTone.primary => cs.primary,
      PrismGlassTone.destructive => cs.error,
      PrismGlassTone.regular => null,
    };

    // Inside a shared GooSurface, all panes share one regular liquid-glass
    // medium, so destructive/primary tones express emphasis via foreground color.
    final Color enabledForeground = inGoo
        ? switch (tone) {
            PrismGlassTone.primary => cs.primary,
            PrismGlassTone.destructive => cs.error,
            PrismGlassTone.regular => cs.onSurface,
          }
        : switch (tone) {
            PrismGlassTone.primary => cs.onPrimary,
            PrismGlassTone.destructive => cs.onError,
            PrismGlassTone.regular => cs.onSurface,
          };
    final Color disabledForeground = cs.onSurface.withValues(alpha: 0.38);

    final Color fallbackFill = switch (tone) {
      PrismGlassTone.primary => cs.primary,
      PrismGlassTone.destructive => cs.error,
      PrismGlassTone.regular => cs.surfaceContainerHigh,
    };
    final Color disabledFallbackFill = cs.onSurface.withValues(alpha: 0.10);

    final height = compact ? 36.0 : 40.0;
    final hPad = compact ? 12.0 : 18.0;

    final ButtonBackground? backgroundLayer = inGoo
        ? const ButtonBackground(GooSurface.buttonBackground)
        : glass
        ? LiquidGlass.buttonBackground(
            cs,
            (states) =>
                states.contains(WidgetState.disabled) ? null : tintColor,
          )
        : null;

    final style = ButtonStyle.from(
      backgroundColor: (glass || inGoo) ? Colors.transparent : fallbackFill,
      disabledBackgroundColor: (glass || inGoo)
          ? Colors.transparent
          : disabledFallbackFill,
      foregroundColor: enabledForeground,
      disabledForegroundColor: disabledForeground,
      minimumSize: Size(compact ? 48 : 64, height),
      padding: EdgeInsets.symmetric(horizontal: hPad),
      iconSize: compact ? 16 : 18,
      tapTargetSize: TapTargetSize.shrinkWrap,
      backgroundLayer: backgroundLayer,
      pressLook: (glass || inGoo) ? PressLook.none : PressLook.tint,
      ringStandsOff: true,
    );

    final labelWidget = Text(label);
    final button = icon == null
        ? FilledButton(
            onPressed: onPressed,
            style: style,
            child: labelWidget,
          )
        : FilledButton.icon(
            onPressed: onPressed,
            style: style,
            icon: GlyphIcon(
              icon!,
              size: compact ? 15 : 17,
              color: enabled ? enabledForeground : disabledForeground,
            ),
            label: labelWidget,
          );

    Widget result = ElasticPress(
      enabled: enabled,
      maxGrowth: inGoo ? 9 : 12,
      maxPull: inGoo ? 5.5 : 8,
      child: button,
    );

    if (absorbDrag) {
      result = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (_) {},
        onVerticalDragUpdate: (_) {},
        onHorizontalDragStart: (_) {},
        onHorizontalDragUpdate: (_) {},
        child: result,
      );
    }

    return result;
  }
}

class PrismGlassIconButton extends StatelessWidget {
  const PrismGlassIconButton({
    super.key,
    required this.glyph,
    required this.onPressed,
    this.size = TonalButtonSize.section,
    this.iconSize = 18,
    this.color,
    this.absorbDrag = false,
    this.elastic = true,
  });

  final Glyph glyph;
  final VoidCallback? onPressed;
  final TonalButtonSize size;
  final double iconSize;
  final Color? color;
  final bool absorbDrag;

  /// Wraps the button in [ElasticPress]. Set to `false` when placed inside
  /// [PopupAnchor.targetBuilder] (and wrap [PopupAnchor] with [ElasticPress]
  /// outside) so the popup snapshot captures the button at rest rather than
  /// mid-swell.
  final bool elastic;

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    final enabled = onPressed != null;
    Widget result = TonalButtonTheme(
      glass: glass,
      size: size,
      child: IconButton(
        onPressed: onPressed,
        icon: GlyphIcon(
          glyph,
          size: iconSize,
          color: color ?? cs.onSurface,
        ),
      ),
    );
    if (elastic) {
      result = ElasticPress(
        enabled: enabled,
        child: result,
      );
    }
    if (absorbDrag) {
      result = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (_) {},
        onVerticalDragUpdate: (_) {},
        onHorizontalDragStart: (_) {},
        onHorizontalDragUpdate: (_) {},
        child: result,
      );
    }
    return result;
  }
}
