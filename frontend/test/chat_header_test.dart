import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/providers/pi_view_model.dart';
import 'package:pi_mobile_agent/screens/home_screen.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/widgets/context_meter.dart';
import 'package:pi_mobile_agent/widgets/pane_header.dart';
import 'package:provider/provider.dart';

import 'support/app_menu.dart';

/// A backend that reports the conversation its Pi process is actually in, which
/// is the only thing that can say what the chat's header should show.
class _NamedService extends PiService {
  final StreamController<PiState> _states = StreamController<PiState>.broadcast();

  static const livePath = '/home/adam/.pi/agent/sessions/--home-adam--/live.jsonl';

  String? sessionName;
  String cwd = '/home/adam/source/repos/pi-mobile-agent';

  /// What the app asked to rename the session to.
  final List<String?> renames = [];

  @override
  Stream<PiState> get stateUpdates => _states.stream;
  @override
  Stream<PiEvent> get events => const Stream.empty();
  @override
  bool get isConnected => true;
  @override
  Future<List<PiModel>> getAvailableModels() async => const [];
  @override
  Future<List<Map<String, dynamic>>> loadCurrentHistory() async => const [];

  @override
  Future<PiSessionStats> getSessionStats() async => PiSessionStats.fromJson({
        'tokens': {'input': 1000, 'output': 0, 'total': 1000},
        'contextUsage': {'tokens': 1000, 'contextWindow': 200000, 'percent': 1},
      });

  @override
  Future<void> refreshState() async => push();

  @override
  Future<List<PiSessionInfo>> listSessions() async => [
        PiSessionInfo(
          path: livePath,
          id: 'live',
          cwd: cwd,
          name: sessionName,
          preview: 'the first message',
          messageCount: 3,
          modified: DateTime.now(),
        ),
      ];

  @override
  Future<void> renameSession(String sessionPath, String? name) async {
    renames.add(name);
    sessionName = name;
    // The live Pi writes the name into the session it is holding, and the state
    // it reports afterwards is what the bar shows. Simulating the write without
    // the report is how a test passes over a bar that never updates.
    push();
  }

  @override
  Future<void> newSession() async {
    // Pi starts a fresh conversation with no name on it, and the backend asks
    // for the state again right after - which is the report that has to arrive.
    sessionName = null;
    push();
  }

  void push() {
    _states.add(PiState(
      cwd: cwd,
      cwdDisplay: '~/${cwd.split('/').skip(3).join('/')}',
      sessionName: sessionName,
    ));
  }
}

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<(_NamedService, PiViewModel)> pumpHome(
    WidgetTester tester, {
    String? sessionName,
    String? cwd,
    Size width = const Size(390, 844),
  }) async {
    tester.view.physicalSize = width;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = _NamedService()
      ..sessionName = sessionName
      ..cwd = cwd ?? '/home/adam/source/repos/pi-mobile-agent';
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
    service.push();
    await settle(tester);
    return (service, viewModel);
  }

  /// Scoped to the chat's header: the same words are in the list of sessions.
  Finder header(String text) => find.descendant(
      of: find.ancestor(
          of: find.byType(ContextMeter), matching: find.byType(PaneHeader)),
      matching: find.text(text));

  const name = 'garden siren diagnosis';
  const longName =
      'refactor the mobile agent title bar layout and context meter';

  testWidgets('the header names the conversation', (tester) async {
    final (_, viewModel) = await pumpHome(tester, sessionName: name);

    expect(header(name), findsOneWidget);
    expect(find.byTooltip('$name\n/home/adam/source/repos/pi-mobile-agent'),
        findsOneWidget,
        reason: 'which directory it is in has a place of its own now, and is '
            'still one press away from here');

    viewModel.dispose();
  });

  testWidgets('an unnamed session is called by its directory', (tester) async {
    final (_, viewModel) = await pumpHome(tester);

    expect(header('pi-mobile-agent'), findsOneWidget,
        reason: 'a true thing about it, rather than a placeholder for a name');

    viewModel.dispose();
  });

  testWidgets('a long name gives way to the controls, at every width',
      (tester) async {
    for (final width in const [Size(390, 844), Size(1000, 800), Size(1440, 900)]) {
      final (_, viewModel) =
          await pumpHome(tester, sessionName: longName, width: width);

      expect(tester.takeException(), isNull);
      expect(tester.getRect(header(longName)).right,
          lessThanOrEqualTo(tester.getRect(find.byType(ContextMeter)).left),
          reason: 'at $width');

      viewModel.dispose();
    }
  });

  testWidgets('renaming the live session renames the header', (tester) async {
    final (service, viewModel) = await pumpHome(tester, sessionName: name);

    await openSessionPicker(tester);
    await openSessionMenu(tester, name);
    await tester.tap(find.text('Rename'));
    await settle(tester);
    await tester.enterText(
      find.descendant(
          of: find.byType(AlertDialog), matching: find.byType(TextField)),
      'title bar layout work',
    );
    await tester.tap(find.text('Save'));
    await settle(tester);
    await openTab(tester, 'Chat');

    expect(service.renames, ['title bar layout work']);
    expect(header('title bar layout work'), findsOneWidget,
        reason: 'the header shows the name Pi reports for the session it is in, '
            'so renaming where you are has to show up where you are');

    viewModel.dispose();
  });

  testWidgets('a new session clears the name', (tester) async {
    final (_, viewModel) = await pumpHome(tester, sessionName: name);

    await viewModel.startNewSession();
    await settle(tester);

    expect(header(name), findsNothing,
        reason: 'a header still naming the conversation that was just left '
            'behind describes a session it is no longer in');

    viewModel.dispose();
  });
}
