import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

class PrismPageBar extends StatelessWidget implements PreferredSizeWidget {
  const PrismPageBar({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
  });

  final Widget title;
  final Widget? leading;
  final List<Widget> actions;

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
      builder: (_) => AppBar(
        leading: leading,
        title: title,
        titleSpacing: 16,
        titleTextStyle: AppTextStyle.title2
            .of(context, emphasized: true)
            .copyWith(color: cs.onSurface),
        actions: actions.isEmpty
            ? const []
            : genActions(actions, edge: AppBarActionEdge.container),
      ),
    );
  }
}
