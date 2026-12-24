import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/main.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/widgets/pane_header.dart';
import 'package:pi_mobile_agent/utils/canvas_layout.dart';
import 'package:provider/provider.dart';

/// A service that reports a live connection, so HomeScreen renders the chat and
/// the prompt panel instead of the connecting spinner.
class FakeService extends PiService {
  final _events = StreamController<PiEvent>.broadcast();

  @override
  Stream<PiState> get stateUpdates => const Stream.empty();

  @override
  Stream<PiEvent> get events => _events.stream;

  @override
  bool get isConnected => true;

  @override
  Future<List<PiModel>> getAvailableModels() async => const [];

  @override
  Future<void> sendPrompt(String message,
      {List<PiImage> images = const []}) async {}
}

/// iPhone-shaped surface, logical pixels.
const phoneSize = Size(390, 844);

/// What an installed PWA on a notched iPhone reports once the page is allowed to
/// draw under the status bar and the home indicator (see
/// lib/utils/browser_viewport_web.dart).
const notchedInsets = EdgeInsets.only(top: 44, left: 0, right: 0, bottom: 34);

/// Pump the real app the way main.dart does, with the safe areas the browser
/// reported.
Future<void> pumpApp(WidgetTester tester, EdgeInsets insets,
    {Size size = phoneSize}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  // The theme provider is part of how the app is built now, not an optional
  // extra: MyApp is the widget that builds MaterialApp, and MaterialApp needs to
  // be told which theme to build with.
  await tester.pumpWidget(ChangeNotifierProvider<AppearanceController>.value(
    value: AppearanceController(),
    child: MyApp(
      service: FakeService(),
      safeArea: ValueNotifier<BrowserInsets?>(BrowserInsets(safeArea: insets)),
    ),
  ));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('the tabs dip into the home-indicator band, and no further',
      (tester) async {
    await pumpApp(tester, notchedInsets);

    final screen = tester.getRect(find.byType(Scaffold));
    final tabs = tester.getRect(find.byType(NavigationBar));
    final label = tester.getRect(find.text('Sessions'));

    expect(tabs.bottom, screen.bottom,
        reason: 'the bar is painted to the edge; it is what is in it that has to '
            'keep clear');
    // The band is a swipe zone, not a dead zone: the tabs reach 12px into it
    // instead of being pushed a whole 34px band above it.
    expect(tabs.height, 64 + notchedInsets.bottom - 12);
    expect(screen.bottom - label.bottom, greaterThan(10),
        reason: 'where a tap would compete with the home gesture');
  });

  testWidgets('the prompt field stands just above the tabs', (tester) async {
    for (final insets in [EdgeInsets.zero, notchedInsets]) {
      await pumpApp(tester, insets);
      final field = tester.getRect(find.byType(TextField));
      final tabs = tester.getRect(find.byType(NavigationBar));
      expect(tabs.top - field.bottom, 10,
          reason: 'the inset is spent once, under the tabs, not again under the '
              'field');
    }
  });

  testWidgets('the header keeps clear of the notch', (tester) async {
    await pumpApp(tester, notchedInsets);
    expect(tester.getRect(find.byType(PaneHeader).first).top, notchedInsets.top);
  });

  testWidgets('beside a pane there are no tabs, so the field keeps clear itself',
      (tester) async {
    await pumpApp(tester, notchedInsets, size: const Size(1100, 800));
    final field = tester.getRect(find.byType(TextField));
    expect(find.byType(NavigationBar), findsNothing);
    expect(800 - field.bottom, notchedInsets.bottom - 12);
  });

  testWidgets('side insets in landscape are kept clear of', (tester) async {
    await pumpApp(
      tester,
      const EdgeInsets.only(top: 0, left: 47, right: 47, bottom: 21),
      size: const Size(844, 390),
    );

    final field = tester.getRect(find.byType(TextField));
    expect(field.left, greaterThanOrEqualTo(47));
    expect(field.right, lessThanOrEqualTo(844 - 47));
    expect(tester.takeException(), isNull);
  });
}
