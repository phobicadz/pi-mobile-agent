import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/providers/pi_view_model.dart';
import 'package:pi_mobile_agent/screens/home_screen.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:provider/provider.dart';

import 'support/app_menu.dart';

/// A connected backend that reports a working directory, which is what the menu
/// describes in its header.
class _MenuService extends PiService {
  final _states = StreamController<PiState>.broadcast();

  @override
  Stream<PiState> get stateUpdates => _states.stream;

  @override
  Stream<PiEvent> get events => const Stream.empty();

  @override
  Future<List<PiModel>> getAvailableModels() async => const [];

  @override
  bool get isConnected => true;

  @override
  Future<void> refreshState() async {}

  void reportDirectory(String cwd, String cwdDisplay) {
    _states.add(PiState(cwd: cwd, cwdDisplay: cwdDisplay));
  }
}

Future<(PiViewModel, _MenuService)> pumpHome(WidgetTester tester) async {
  final service = _MenuService();
  final viewModel = PiViewModel(piService: service);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppearanceController>(
      create: (_) => AppearanceController(),
      child: ChangeNotifierProvider<PiViewModel>.value(
        value: viewModel,
        child: const MaterialApp(home: HomeScreen()),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return (viewModel, service);
}

void main() {
  testWidgets('the settings say in words what each control does',
      (tester) async {
    final (viewModel, _) = await pumpHome(tester);

    await openAppMenu(tester);

    for (final label in const [
      'Switch to dark mode',
      'Color scheme',
      'Chat text size',
    ]) {
      expect(find.text(label), findsOneWidget);
    }

    viewModel.dispose();
  });

  testWidgets('they open from beside the chat on a wide window too',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final (viewModel, _) = await pumpHome(tester);

    await openAppMenu(tester);

    expect(tester.getRect(find.byType(Drawer)).left, 0,
        reason: 'from the side its button is on');
    expect(find.text('Color scheme'), findsOneWidget);

    viewModel.dispose();
  });

  testWidgets('the menu states what the app is currently set to',
      (tester) async {
    final (viewModel, service) = await pumpHome(tester);
    service.reportDirectory('/home/adam/source/repos/pi-mobile-agent',
        '~/source/repos/pi-mobile-agent');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    await openAppMenu(tester);

    expect(find.text('Connected'), findsOneWidget,
        reason: 'the dot in the bar is a colour with no words attached to it; '
            'the menu is where those words exist');
    expect(find.text('~/source/repos/pi-mobile-agent'), findsWidgets,
        reason:
            'which directory a new session would be started in is the thing '
            'a person is deciding when they open this menu');
    await scrollMenuIntoView(tester, find.textContaining('% of the size'));
    expect(find.textContaining('100% of the size the chat was designed at'),
        findsOneWidget,
        reason:
            'a size control that does not say the current size is a control '
            'with no idea what it is set to');

    viewModel.dispose();
  });
}
