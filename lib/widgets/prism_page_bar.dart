import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// Builds a transparent edge-to-edge [SystemUiOverlayStyle] whose status bar
/// icons and gesture navigation bar contrast against [brightness].
SystemUiOverlayStyle prismSystemUiOverlayStyle(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final iconBrightness = isDark ? Brightness.light : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: const Color(0x00000000),
    statusBarBrightness: brightness,
    statusBarIconBrightness: iconBrightness,
    systemStatusBarContrastEnforced: false,
    systemNavigationBarColor: const Color(0x00000000),
    systemNavigationBarDividerColor: const Color(0x00000000),
    systemNavigationBarIconBrightness: iconBrightness,
    systemNavigationBarContrastEnforced: false,
  );
}

class PrismPageBar extends StatelessWidget implements PreferredSizeWidget {
  const PrismPageBar({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
    this.titleTextStyle,
    this.titleSpacing,
    this.transitionKey,
  });

  final Widget title;
  final Widget? leading;
  final List<Widget> actions;
  final TextStyle? titleTextStyle;
  final double? titleSpacing;
  final Object? transitionKey;

  static final _noChange = Listenable.merge(const []);
  static final _notLoading = ValueNotifier<bool>(false);

  @override
  Size get preferredSize => const Size.fromHeight(pageToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    return ScaffoldBar(
      isCompact: false,
      listenable: _noChange,
      loading: _notLoading,
      builder: (_) {
        final bar = AppBar(
          key: transitionKey == null ? null : ValueKey(transitionKey),
          leading: leading,
          title: title,
          titleSpacing: titleSpacing ?? (leading != null ? 4 : 16),
          titleTextStyle:
              titleTextStyle ??
              AppTextStyle.title2
                  .of(context, emphasized: true)
                  .copyWith(color: cs.onSurface),
          systemOverlayStyle: prismSystemUiOverlayStyle(cs.brightness),
          actions: actions.isEmpty
              ? const []
              : genActions(actions, edge: AppBarActionEdge.container),
        );
        if (transitionKey == null) return bar;
        return PageTransitionSwitcher(
          duration: context.motionDuration(fadeTabDuration),
          transitionBuilder: (child, primary, secondary) =>
              FadeThroughTransition(
                animation: primary,
                secondaryAnimation: secondary,
                child: child,
              ),
          child: bar,
        );
      },
    );
  }
}
