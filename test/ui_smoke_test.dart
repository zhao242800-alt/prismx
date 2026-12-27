import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:prismx/l10n.dart';
import 'package:prismx/pages/settings_page.dart';
import 'package:prismx/pages/video_player_page.dart';
import 'package:prismx/state/app_controller.dart';

Widget _wrapPrismApp(Widget home, {LiquidGlassQuality? glass}) {
  return PrismApp(
    title: 'PrismX Test',
    liquidGlass: glass,
    localizationsDelegates: const [PrismXLocalizations.delegate],
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF007AFF),
        brightness: Brightness.dark,
        style: ColorStyle.vivid,
      ),
    ),
    home: ViewScope(
      size: const Size(412, 915),
      isMobile: true,
      child: home,
    ),
  );
}

void main() {
  testWidgets('VideoPlayerPage mounts cleanly with liquid_glass_widgets', (
    tester,
  ) async {
    for (final quality in [
      null,
      LiquidGlassQuality.standard,
      LiquidGlassQuality.ultra,
    ]) {
      await tester.pumpWidget(
        _wrapPrismApp(
          const VideoPlayerPage(
            filePath: '/nonexistent/sample.mp4',
            title: '测试视频',
            subtitle: 'X · 00:12',
          ),
          glass: quality,
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('测试视频'), findsOneWidget);
      expect(find.text('X · 00:12'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('SettingsPage shows Check for Updates and repo rows', (
    tester,
  ) async {
    final controller = AppController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _wrapPrismApp(
        SettingsPage(controller: controller),
        glass: LiquidGlassQuality.ultra,
      ),
    );
    await tester.pump();

    await tester.drag(find.byType(ListView), const Offset(0, -1600));
    await tester.pumpAndSettle();

    expect(find.text('关于与更新'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('当前版本 v1.2.0'), findsOneWidget);
    expect(find.text('项目主页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
