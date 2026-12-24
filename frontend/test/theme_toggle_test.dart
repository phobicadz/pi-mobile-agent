import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/main.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/widgets/pane_header.dart';
import 'package:pi_mobile_agent/utils/canvas_layout.dart';
import 'package:provider/provider.dart';

import 'support/app_menu.dart';

/// A live connection, so the app bar renders its actions instead of the
/// connecting screen.
class FakeService extends PiService {
  @override
  Stream<PiState> get stateUpdates => const Stream.empty();

  @override
  Stream<PiEvent> get events => const Stream.empty();

  @override
  Future<List<PiModel>> getAvailableModels() async => const [];

  @override
  bool get isConnected => true;

  @override
  Future<void> refreshState() async {}
}

/// Pump the app the way main.dart does, theme provider included.
Future<AppearanceController> pumpApp(WidgetTester tester,
    {Size size = const Size(900, 1200)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final appearance = AppearanceController();
  await tester.pumpWidget(
    ChangeNotifierProvider<AppearanceController>.value(
      value: appearance,
      child: MyApp(
        service: FakeService(),
        safeArea: ValueNotifier<BrowserInsets?>(null),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return appearance;
}

/// Press the theme row in the menu and let the change land.
///
/// MaterialApp animates from one theme into the other, so checking the frame
/// right after the press still sees the theme that was there before it.
Future<void> pressThemeButton(WidgetTester tester, IconData offering) async {
  await tester.tap(find.byIcon(offering));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  Brightness brightnessOf(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(PaneHeader).first)).brightness;

  testWidgets('the theme button switches the whole app to dark',
      (tester) async {
    final appearance = await pumpApp(tester);

    // The test surface is light, and the app starts by following it.
    expect(appearance.themeMode, ThemeMode.system);
    expect(brightnessOf(tester), Brightness.light);

    await openAppMenu(tester);
    expect(find.byIcon(Icons.dark_mode), findsOneWidget,
        reason: 'the menu offers the thing the screen is not');

    await pressThemeButton(tester, Icons.dark_mode);

    expect(appearance.themeMode, ThemeMode.dark);
    expect(brightnessOf(tester), Brightness.dark,
        reason: 'the theme MaterialApp builds with, not the colours of one '
            'widget inside it');
    expect(find.byIcon(Icons.dark_mode), findsNothing);
    expect(find.byIcon(Icons.light_mode), findsOneWidget);

    appearance.dispose();
  });

  testWidgets('the menu switches back to light', (tester) async {
    final appearance = await pumpApp(tester);

    await openAppMenu(tester);
    await pressThemeButton(tester, Icons.dark_mode);
    expect(brightnessOf(tester), Brightness.dark);

    await pressThemeButton(tester, Icons.light_mode);

    expect(appearance.themeMode, ThemeMode.light);
    expect(brightnessOf(tester), Brightness.light);
    expect(find.byIcon(Icons.dark_mode), findsOneWidget);

    appearance.dispose();
  });

  testWidgets('every place fits a phone', (tester) async {
    final appearance = await pumpApp(tester, size: const Size(390, 844));

    for (final tab in const ['Edits', 'Files', 'Sessions', 'Chat']) {
      await openTab(tester, tab);
      expect(tester.takeException(), isNull,
          reason: '$tab has a header with controls in it, and an overflow is '
              'content that cannot be seen');
    }

    appearance.dispose();
  });
}
