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

/// A backend with a directory to browse, so the pane has something real in it.
class _BrowseService extends PiService {
  final StreamController<PiState> _states = StreamController<PiState>.broadcast();

  String cwd = '/home/adam/project';
  final List<String?> listed = [];

  @override
  Future<String> setWorkingDirectory(String path) async {
    cwd = path;
    pushState();
    return path;
  }

  @override
  Stream<PiState> get stateUpdates => _states.stream;

  @override
  Stream<PiEvent> get events => const Stream.empty();

  @override
  bool get isConnected => true;

  @override
  Future<List<PiModel>> getAvailableModels() async => const [];

  @override
  Future<void> refreshState() async {}

  @override
  Future<PiSessionStats> getSessionStats() async => PiSessionStats.fromJson({
        'tokens': {
          'input': 0,
          'output': 0,
          'total': 0
        },
      });

  @override
  Future<List<Map<String, dynamic>>> loadCurrentHistory() async => const [];

  @override
  Future<FileListing> listFiles({String? path}) async {
    listed.add(path);
    final target = path ?? cwd;
    return FileListing(
      path: target,
      parent: '/home/adam',
      current: cwd,
      cwdDisplay: '~/project',
      roots: [
        DirEntry(name: 'adam', path: '/home/adam', isDirectory: true),
      ],
      entries: [
        DirEntry(name: 'src', path: '$target/src', isDirectory: true),
        DirEntry(
            name: 'index.ts',
            path: '$target/index.ts',
            isDirectory: false,
            size: 120),
      ],
      recent: const ['/home/adam/other'],
    );
  }

  void pushState() {
    _states.add(PiState(
      cwd: cwd,
      cwdDisplay: '~/project',
      gitBranch: 'main',
    ));
  }
}

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(WidgetTester tester, _BrowseService service) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
    await settle(tester);
  }

  testWidgets('the pane opens on the directory Pi works in, when asked for',
      (tester) async {
    final service = _BrowseService();
    await pumpHome(tester, service);
    service.pushState();
    await settle(tester);

    expect(service.listed, isEmpty,
        reason: 'nobody has looked at the files yet, so nobody has asked for '
            'them');

    await openTab(tester, 'Files');

    expect(find.byTooltip('/home/adam/project'), findsOneWidget);
    expect(find.text('src'), findsOneWidget);
    expect(find.text('Pi is working in this folder'), findsOneWidget);
    expect(find.text('Set as working directory'), findsNothing,
        reason: 'it already is');
  });

  testWidgets('another folder can be made the working directory',
      (tester) async {
    final service = _BrowseService();
    await pumpHome(tester, service);
    service.pushState();
    await settle(tester);
    await openTab(tester, 'Files');

    await tester.tap(find.text('src'));
    await settle(tester);
    await tester.tap(find.text('Set as working directory'));
    await settle(tester);

    expect(service.cwd, '/home/adam/project/src');
    expect(find.byType(TextField), findsOneWidget,
        reason: 'moving Pi starts a fresh conversation there, so the chat is '
            'what comes next');

    await openTab(tester, 'Files');
    expect(find.byTooltip('/home/adam/project/src'), findsOneWidget);
    expect(find.text('Pi is working in this folder'), findsOneWidget);
  });

  testWidgets('coming back to the pane lists the same folder again',
      (tester) async {
    final service = _BrowseService();
    await pumpHome(tester, service);
    service.pushState();
    await settle(tester);
    await openTab(tester, 'Files');
    await tester.tap(find.text('src'));
    await settle(tester);

    await openTab(tester, 'Chat');
    await openTab(tester, 'Files');

    expect(service.listed.last, '/home/adam/project/src',
        reason: 'Pi has probably changed something in the meantime, and the '
            'place that was being looked at is still the one to look at');
  });
}
