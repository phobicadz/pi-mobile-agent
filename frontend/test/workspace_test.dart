import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/providers/pi_view_model.dart';
import 'package:pi_mobile_agent/screens/home_screen.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/widgets/chat_bubble.dart';
import 'package:pi_mobile_agent/widgets/chat_list.dart';
import 'package:pi_mobile_agent/widgets/edits_pane.dart';
import 'package:pi_mobile_agent/widgets/file_browser.dart';
import 'package:pi_mobile_agent/widgets/sessions_pane.dart';
import 'package:pi_mobile_agent/widgets/turn_status.dart';
import 'package:provider/provider.dart';

import 'support/app_menu.dart';

const _cwd = '/repo';

class _Service extends PiService {
  final _events = StreamController<PiEvent>.broadcast();
  final _states = StreamController<PiState>.broadcast();
  List<Map<String, dynamic>> history = [];
  int sessionLoads = 0;

  /// What the app asked for, in the order it asked.
  final List<String> asked = [];

  @override
  Stream<PiEvent> get events => _events.stream;
  @override
  Stream<PiState> get stateUpdates => _states.stream;
  @override
  bool get isConnected => true;
  @override
  Future<List<PiModel>> getAvailableModels() async => const [];
  @override
  Future<void> refreshState() async {}
  @override
  Future<void> sendPrompt(String message,
      {List<PiImage> images = const []}) async {}
  @override
  Future<PiSessionStats> getSessionStats() async =>
      PiSessionStats.fromJson(const {});
  @override
  Future<List<Map<String, dynamic>>> loadCurrentHistory() async {
    asked.add('history');
    return history;
  }

  @override
  Future<List<Map<String, dynamic>>> resumeSession(String sessionPath) async =>
      history;
  @override
  Future<FileListing> listFiles({String? path}) async => FileListing(
      path: path ?? _cwd, current: _cwd, roots: [], entries: [], recent: []);
  @override
  Future<List<PiSessionInfo>> listSessions() async {
    sessionLoads++;
    asked.add('sessions');
    return [];
  }

  void push({String? session}) =>
      _states.add(PiState(cwd: _cwd, sessionFile: session));
  void emit(Map<String, dynamic> event) =>
      _events.add(PiEvent(type: event['type'] as String, data: event));
}

Map<String, dynamic> _user(String text) => {'role': 'user', 'content': text};

/// One of Pi's messages: some text, some calls. Pi sends one per step.
List<Map<String, dynamic>> _step(String id,
        {String text = '', Map<String, dynamic>? edit, String? command}) =>
    [
      {
        'role': 'assistant',
        'id': id,
        'content': [
          if (text.isNotEmpty) {'type': 'text', 'text': text},
          if (edit != null)
            {
              'type': 'toolCall',
              'id': '$id-e',
              'name': 'edit',
              'arguments': edit
            },
          if (command != null)
            {
              'type': 'toolCall',
              'id': '$id-b',
              'name': 'bash',
              'arguments': {'command': command}
            },
        ],
      },
      if (edit != null)
        {'role': 'toolResult', 'toolCallId': '$id-e', 'content': 'done'},
      if (command != null)
        {'role': 'toolResult', 'toolCallId': '$id-b', 'content': 'done'},
    ];

Map<String, dynamic> _edit(String path) => {
      'path': path,
      'edits': [
        {'oldText': 'before', 'newText': 'after'}
      ],
    };

final _conversation = [
  _user('fix it'),
  ..._step('a', text: 'Looking first.', command: 'ls'),
  ..._step('b', edit: _edit('lib/one.dart')),
  ..._step('c', edit: _edit('/repo/lib/one.dart')),
  ..._step('d', edit: _edit('lib/two.dart')),
  ..._step('e', text: 'All fixed.'),
];

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<(_Service, PiViewModel)> pumpHome(WidgetTester tester,
      {Size size = const Size(390, 844),
      List<Map<String, dynamic>>? history}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _Service()..history = history ?? _conversation;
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

  List<ChatBubble> bubbles(WidgetTester tester) =>
      tester.widgetList<ChatBubble>(find.byType(ChatBubble)).toList();

  group('the places', () {
    testWidgets('are tabs on a phone', (tester) async {
      final (_, viewModel) = await pumpHome(tester);

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(ChatList), findsOneWidget);
      expect(find.byType(EditsPane), findsNothing);

      await openTab(tester, 'Edits');
      expect(find.byType(EditsPane), findsOneWidget);
      expect(find.byType(ChatList), findsNothing);

      viewModel.dispose();
    });

    testWidgets('stand beside the chat when there is room', (tester) async {
      final (_, viewModel) =
          await pumpHome(tester, size: const Size(1440, 900));

      expect(find.byType(NavigationBar), findsNothing);
      final sessions = tester.getRect(find.byType(SessionsPane));
      final chat = tester.getRect(find.byType(ChatList));
      final edits = tester.getRect(find.byType(EditsPane));
      expect(sessions.right, lessThanOrEqualTo(chat.left));
      expect(chat.right, lessThanOrEqualTo(edits.left));
      expect(tester.takeException(), isNull);

      viewModel.dispose();
    });

    testWidgets('share one side pane when there is room for two, not three',
        (tester) async {
      final (_, viewModel) =
          await pumpHome(tester, size: const Size(1000, 800));

      expect(find.byType(SessionsPane), findsOneWidget);
      expect(find.byType(EditsPane), findsNothing);

      await tester.tap(find.text('Review 2 edited files'));
      await settle(tester);
      expect(find.byType(EditsPane), findsOneWidget);
      expect(find.byType(ChatList), findsOneWidget,
          reason: 'the chat gives up nothing for it');

      await tester.tap(find.text('Files'));
      await settle(tester);
      expect(find.byType(FileBrowser), findsOneWidget);
      expect(tester.takeException(), isNull);

      viewModel.dispose();
    });

    testWidgets('keep the draft and the scroll when the window changes shape',
        (tester) async {
      final (_, viewModel) = await pumpHome(tester);
      await tester.enterText(find.byType(TextField), 'half a thought');
      final before = tester.state(find.byType(ChatList));

      tester.view.physicalSize = const Size(1440, 900);
      await settle(tester);

      expect(find.text('half a thought'), findsOneWidget);
      expect(tester.state(find.byType(ChatList)), same(before));
      expect(tester.takeException(), isNull);

      viewModel.dispose();
    });
  });

  testWidgets('the message being answered stays in view above the keyboard',
      (tester) async {
    final (_, viewModel) = await pumpHome(tester, history: [
      for (var i = 0; i < 20; i++) ...[
        _user('question $i'),
        ..._step('k$i', text: 'answer $i'),
      ],
    ]);
    expect(find.text('answer 19'), findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await settle(tester);

    final field = tester.getRect(find.byType(TextField));
    expect(field.bottom, lessThanOrEqualTo(844 - 336));
    expect(tester.getRect(find.text('answer 19')).bottom, lessThan(field.top),
        reason: 'the keyboard takes half the chat, and the half it would hide is '
            'the end of it');

    viewModel.dispose();
  });

  group('a run is one reply', () {
    testWidgets('its messages are drawn as one bubble', (tester) async {
      final (_, viewModel) = await pumpHome(tester);

      final run =
          bubbles(tester).where((b) => b.message.role == 'assistant').toList();
      expect(run, hasLength(5));
      expect(run.map((b) => b.joinsPrevious), [false, true, true, true, true]);
      expect(run.map((b) => b.joinsNext), [true, true, true, true, false]);

      final rects = [
        for (var i = 0; i < run.length; i++)
          tester.getRect(find.byWidget(run[i])),
      ];
      for (var i = 1; i < rects.length; i++) {
        expect(
            rects[i].top, moreOrLessEquals(rects[i - 1].bottom, epsilon: 0.01),
            reason: 'a gap between two segments is a gap in one bubble');
      }

      viewModel.dispose();
    });

    testWidgets('it is copied whole, from one button', (tester) async {
      final (_, viewModel) = await pumpHome(tester);

      expect(find.byIcon(Icons.content_copy), findsNWidgets(2),
          reason: 'one for the prompt and one for the answer');
      expect(bubbles(tester).last.copyText, 'Looking first.\n\nAll fixed.');

      viewModel.dispose();
    });

    testWidgets('a prompt ends it', (tester) async {
      final (_, viewModel) = await pumpHome(tester, history: [
        ..._conversation,
        _user('and again'),
        ..._step('f', text: 'Done again.'),
      ]);

      final last = bubbles(tester).last;
      expect(last.message.content, 'Done again.');
      expect(last.joinsPrevious, isFalse);

      viewModel.dispose();
    });

    testWidgets('it says it is still going while a tool runs', (tester) async {
      final (service, viewModel) = await pumpHome(tester);
      await viewModel.submitPrompt('run the tests');
      service
        ..emit({'type': 'agent_start'})
        ..emit({
          'type': 'message_start',
          'message': {'role': 'assistant', 'id': 'g', 'content': []}
        })
        ..emit({
          'type': 'message_end',
          'message': {'role': 'assistant', 'id': 'g', 'content': []}
        })
        ..emit({
          'type': 'tool_execution_start',
          'toolCallId': 'g1',
          'toolName': 'bash',
          'args': {'command': 'flutter test'}
        });
      await settle(tester);

      expect(find.byType(TurnStatusRow), findsOneWidget,
          reason:
              'Pi has finished the message that called the tool, and without '
              'this a two-minute build looks like a chat that has stopped');

      service.emit({'type': 'agent_end', 'messages': []});
      await settle(tester);
      expect(find.byType(TurnStatusRow), findsNothing);

      viewModel.dispose();
    });
  });

  group('the edits', () {
    testWidgets('are counted by file, and the count opens them',
        (tester) async {
      final (_, viewModel) = await pumpHome(tester);

      expect(
          find.descendant(
              of: find.byType(NavigationBar), matching: find.text('2')),
          findsOneWidget);

      await tester.tap(find.text('Review 2 edited files'));
      await settle(tester);

      expect(find.text('2 files edited'), findsOneWidget);
      expect(find.text('one.dart'), findsOneWidget,
          reason: 'edited twice, by two spellings of its path');
      expect(find.text('two.dart'), findsOneWidget);

      viewModel.dispose();
    });

    testWidgets('a file can be put in the prompt from there', (tester) async {
      final (_, viewModel) = await pumpHome(tester);
      await tester.enterText(find.byType(TextField), 'explain');
      await openTab(tester, 'Edits');

      await tester.tap(find.byIcon(Icons.reply).first);
      await settle(tester);

      expect(find.byType(ChatList), findsOneWidget,
          reason: 'back where the sentence is being written');
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'explain lib/one.dart');

      viewModel.dispose();
    });

    testWidgets('outlive the messages the chat drops', (tester) async {
      final (service, viewModel) = await pumpHome(tester, history: [
        _user('go'),
        ..._step('first', edit: _edit('lib/early.dart')),
        for (var i = 0; i < 120; i++) ..._step('s$i', command: 'echo $i'),
      ]);

      expect(viewModel.messages.length, 100,
          reason: 'the fixture has to be long enough to be trimmed');
      await openTab(tester, 'Edits');
      expect(find.text('early.dart'), findsOneWidget,
          reason:
              'a list of what changed that quietly leaves some out is worse '
              'than none');

      service.history = [];
      await viewModel.resumeSession('/other');
      await settle(tester);
      expect(find.text('early.dart'), findsNothing,
          reason: 'and they belong to the conversation they were made in');

      viewModel.dispose();
    });

    testWidgets('an empty list says what will be in it', (tester) async {
      final (_, viewModel) = await pumpHome(tester, history: [_user('hi')]);
      await openTab(tester, 'Edits');
      expect(find.text('No edits yet'), findsOneWidget);
      viewModel.dispose();
    });
  });

  testWidgets('the conversation is asked for before the list of the others',
      (tester) async {
    final (service, viewModel) =
        await pumpHome(tester, size: const Size(1440, 900));

    expect(service.asked, ['history', 'sessions'],
        reason: 'the backend answers one thing at a time, and the list means '
            'reading every saved session: asked for first, it is what a person '
            'opening the app sits and waits for');

    viewModel.dispose();
  });

  testWidgets('the sessions beside the chat follow it without being asked',
      (tester) async {
    final (service, viewModel) =
        await pumpHome(tester, size: const Size(1440, 900));
    final before = service.sessionLoads;

    service.push(session: '/sessions/new.jsonl');
    await settle(tester);
    expect(service.sessionLoads, before + 1);

    service.push(session: '/sessions/new.jsonl');
    await settle(tester);
    expect(service.sessionLoads, before + 1,
        reason: 'the backend reads every saved file to answer, so it is asked '
            'when something changed and not on every state update');

    viewModel.dispose();
  });
}
