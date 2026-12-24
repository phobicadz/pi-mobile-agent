import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/providers/pi_view_model.dart';
import 'package:pi_mobile_agent/screens/home_screen.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/utils/code_highlight.dart';
import 'package:pi_mobile_agent/utils/dracula_scheme.dart';
import 'package:pi_mobile_agent/utils/tool_step.dart';
import 'package:pi_mobile_agent/widgets/chat_bubble.dart';
import 'package:pi_mobile_agent/widgets/chat_list.dart';
import 'package:pi_mobile_agent/widgets/turn_status.dart';
import 'package:provider/provider.dart';

import 'support/app_menu.dart';

/// What a compact view is for: an agent run is mostly commands and their output,
/// and the same conversation should be readable either in full or as the short
/// version - *what Pi did, and to which files*.
const _path = 'frontend/lib/widgets/chat_bubble.dart';
const _otherPath = 'frontend/test/compact_view_test.dart';
const _old = 'final shell = isShellTool(tool.name);';
const _new = 'final shell = isShellTool(tool.name);\n    final compact = widget.compact;';
const _command = 'flutter build web 2>&1 | tail -4';
const _output = '✓ Built build/web\nTotal summarized in 1.2 seconds';
const _fileBody = 'import package flutter test here is the file content';
const _replyText = 'The build is green, so nothing needs changing.';

const _patchBody = '''*** Begin Patch
*** Update File: frontend/lib/widgets/chat_bubble.dart
@@
-old line
+new line
*** Add File: frontend/test/compact_view_test.dart
@@
+import 'package:flutter_test/flutter_test.dart';
*** End Patch''';

PiTool _edit({String? result}) => PiTool(
      name: 'edit',
      arguments: {
        'path': _path,
        'edits': [
          {'oldText': _old, 'newText': _new},
        ],
      },
      result: result ?? 'Successfully replaced 1 block(s).',
    );

PiTool _bash() =>
    PiTool(name: 'bash', arguments: {'command': _command}, result: _output);

PiTool _read() => PiTool(
      name: 'read',
      arguments: {'path': _path, 'offset': 1, 'limit': 40},
      result: _fileBody,
    );

PiTool _patch() =>
    PiTool(name: 'apply_patch', arguments: {'patch': _patchBody}, result: 'ok');

PiMessage _turn(List<PiTool> tools, {String content = _replyText}) => PiMessage(
      id: 'turn-1',
      role: 'assistant',
      content: content,
      timestamp: DateTime(2026),
      toolCalls: tools,
    );

/// A bubble on its own, in the mode under test.
Future<void> pumpBubble(WidgetTester tester, PiMessage message,
    {required bool compact}) async {
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: Dracula.darkScheme(),
      brightness: Brightness.dark,
    ),
    home: Scaffold(
      body: ListView(
        children: [ChatBubble(message: message, compact: compact)],
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 120));
}

/// Whether a string is drawn anywhere in what is on screen - as a `Text`, or as
/// the source of a highlighted block. A tool result is one or the other
/// depending on whether it looks like code, and a test that only looks for one
/// passes over the case it is not looking at.
bool _shows(WidgetTester tester, String needle) {
  // `Text.data` and `Text.textSpan` are both rendered text: a compact line is
  // one run with the name and the path as spans of it, so a helper that only
  // looked at `data` would report that the line is not on screen at all.
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((w) =>
          w.data ?? w.textSpan?.toPlainText() ?? '')
      .toList();
  final code = tester
      .widgetList<HighlightedCode>(find.byType(HighlightedCode))
      .map((w) => w.source)
      .toList();
  return [...texts, ...code].any((s) => s.contains(needle));
}

/// Stands in for a backend running tool calls, so the whole app can be asked
/// whether the menu's switch reaches the bubbles.
class _ToolService extends PiService {
  final StreamController<PiEvent> _events = StreamController<PiEvent>.broadcast();

  @override
  Stream<PiState> get stateUpdates => const Stream.empty();
  @override
  Stream<PiEvent> get events => _events.stream;
  @override
  Future<List<PiModel>> getAvailableModels() async => const [];
  @override
  bool get isConnected => true;

  /// Pi's own first frame of a run. The busy line is the app saying a run is in
  /// flight, so a fixture that wants it has to say the same thing Pi does.
  void beginRun() =>
      _events.add(PiEvent(type: 'agent_start', data: const <String, dynamic>{}));

  void start(PiTool tool) {
    _events.add(PiEvent(type: 'tool_execution_start', data: {
      'toolCallId': 'call-${tool.name}',
      'toolName': tool.name,
      'args': tool.arguments,
    }));
  }

  void finish(PiTool tool, String result) {
    _events.add(PiEvent(type: 'tool_execution_end', data: {
      'toolCallId': 'call-${tool.name}',
      'toolName': tool.name,
      'result': result,
    }));
  }

  void run(PiTool tool, String result) {
    start(tool);
    finish(tool, result);
  }
}

void main() {
  group('which files a call names', () {
    test('an editing call names the file it changed', () {
      expect(filesNamedBy(_edit()), [_path]);
    });

    test('a read names the file it looked at', () {
      expect(filesNamedBy(_read()), [_path],
          reason: 'the compact view shows the type next to the path, so a read '
              'and an edit are not flattened into the same line - the list can '
              'say what the agent looked at as well as what it changed');
    });

    test('a patch names its files inside its own text', () {
      expect(filesNamedBy(_patch()), [_path, _otherPath],
          reason: 'apply_patch carries the patch and no path argument, so a '
              'view that only looked at arguments would report that nothing '
              'changed when something clearly did');
    });

    test('a file named twice is named once', () {
      expect(
        filesNamedBy(
            PiTool(name: 'edit', arguments: {'path': _path, 'file_path': _path})),
        [_path],
      );
    });
  });

  group('a step as a line', () {
    testWidgets('it says what was done, to what, and how much changed',
        (tester) async {
      await pumpBubble(tester, _turn([_edit()]), compact: true);

      expect(_shows(tester, 'Edited chat_bubble.dart'), isTrue);
      expect(find.text('+1'), findsOneWidget,
          reason: 'one line was added. The other is in both halves of the edit, '
              'and quoting a line is not changing it');
      expect(find.textContaining('\u2212'), findsNothing);
      expect(find.byType(HighlightedCode), findsNothing,
          reason: 'the diff is one tap away, not on the line');
    });

    testWidgets('a tap opens the call in full, and another closes it',
        (tester) async {
      await pumpBubble(tester, _turn([_bash()]), compact: true);
      expect(_shows(tester, 'Ran $_command'), isTrue);
      expect(_shows(tester, _output), isFalse);

      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pump();
      expect(_shows(tester, _output), isTrue,
          reason: 'what a command printed must stay reachable, or a line is a '
              'claim nobody can check');

      await tester.tap(find.byIcon(Icons.expand_less));
      await tester.pump();
      expect(_shows(tester, _output), isFalse);
    });

    testWidgets('a call that failed says so without being opened',
        (tester) async {
      await pumpBubble(
          tester,
          _turn([
            PiTool(
                name: 'bash',
                arguments: {'command': 'make'},
                result: 'no rule to make target',
                isError: true),
          ]),
          compact: true);

      expect(find.text('failed'), findsOneWidget,
          reason: 'whether it worked is what a person scanning a run is checking');
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('a refused edit claims no changed lines', (tester) async {
      await pumpBubble(
          tester, _turn([_edit(result: 'Error: Could not find oldText')]),
          compact: true);
      expect(find.text('failed'), findsOneWidget);
      expect(find.text('+1'), findsNothing);
    });

    testWidgets('a patch over several files is one step', (tester) async {
      await pumpBubble(tester, _turn([_patch()], content: ''), compact: true);
      expect(_shows(tester, 'Edited chat_bubble.dart and 1 more'), isTrue);
      expect(_shows(tester, '*** Begin Patch'), isFalse);
    });

    testWidgets('a long command stays one line inside the bubble',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpBubble(
          tester,
          _turn([
            PiTool(
                name: 'bash',
                arguments: {'command': 'echo ${'a long argument ' * 12}'},
                result: 'ok')
          ], content: ''),
          compact: true);

      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(ChatBubble)).height, lessThan(110));
    });

    testWidgets("Pi's own text is not what the mode hides", (tester) async {
      await pumpBubble(tester, _turn([_edit(), _bash()]), compact: true);
      expect(_shows(tester, _replyText), isTrue);
    });

    testWidgets('in full, every call is drawn open', (tester) async {
      await pumpBubble(tester, _turn([_edit(), _bash()]), compact: false);

      expect(_shows(tester, _path), isTrue);
      expect(_shows(tester, _new), isTrue);
      expect(_shows(tester, _command), isTrue);
      expect(_shows(tester, _output), isTrue);
      expect(find.text('- oldText'), findsOneWidget);
      expect(find.text('output'), findsAtLeastNWidgets(1));
    });

    test('the verb and the target come from what the call was asked', () {
      String line(String name, Map<String, dynamic> args) {
        final step = describeStep(PiTool(name: name, arguments: args));
        return '${step.verb} ${step.target}'.trim();
      }

      expect(line('read', {'path': '/app/lib/main.dart'}), 'Read main.dart');
      expect(line('write', {'path': r'C:\app\main.dart', 'content': 'x'}),
          'Wrote main.dart');
      expect(line('run', {'description': 'build it', 'command': 'make\nmake install'}),
          'Ran make',
          reason: 'the command leads even when it is not the first argument');
      expect(line('grep', {'pattern': 'foo', 'path': 'lib'}), 'Searched foo');
      expect(line('ask_oracle', {'question': 'why'}), 'ask_oracle why',
          reason: 'a tool the app has no verb for is called what Pi calls it');
      expect(line('send_message', {'text': 'hello'}), 'send_message hello',
          reason: 'text with no file to put it in is not an edit');
    });
  });

  group('the rendered bubble and the mode it was rendered in', () {
    testWidgets('the cache cannot hand back the other mode\'s shape',
        (tester) async {
      final message = _turn([_edit(), _bash()]);

      // The same message, the same theme, the same size: only the view mode
      // changes. A body cache keyed without it hands back what it built before,
      // which is the failure this is here to catch - a setting that changes the
      // chat and then does not, because the chat was already built.
      await pumpBubble(tester, message, compact: false);
      expect(_shows(tester, _output), isTrue);

      await pumpBubble(tester, message, compact: true);
      expect(_shows(tester, _output), isFalse);
      expect(_shows(tester, 'Edited chat_bubble.dart'), isTrue,
          reason: 'and the other half of the swap has to arrive too, not just '
              'the half that left');

      await pumpBubble(tester, message, compact: false);
      expect(_shows(tester, _output), isTrue,
          reason: 'the same in the other direction - a compact body cached '
              'against a full view is the same bug wearing the other hat');
    });
  });

  group('the menu switch reaches the chat', () {
    Future<(_ToolService, PiViewModel)> pumpHome(WidgetTester tester) async {
      final service = _ToolService();
      final appearance = AppearanceController();
      final viewModel = PiViewModel(piService: service);
      await tester.pumpWidget(
        ChangeNotifierProvider<AppearanceController>.value(
          value: appearance,
          child: ChangeNotifierProvider<PiViewModel>.value(
            value: viewModel,
            child: const MaterialApp(home: HomeScreen()),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return (service, viewModel);
    }

    /// Press the switch. The menu is left open by the caller, because that is
    /// what the app does with its settings - they are pressed and their effect
    /// watched without closing the menu - and tapping the app bar's menu button
    /// again while the drawer is open is a tap on the drawer.
    Future<void> pressCompact(WidgetTester tester, String title) async {
      final target = menuSwitch(title);
      await scrollMenuIntoView(tester, target);
      await tester.tap(target);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('steps are lines until someone asks for them in full',
        (tester) async {
      final (service, _) = await pumpHome(tester);
      service.beginRun();
      service.run(_edit(), 'Successfully replaced 1 block(s).');
      service.run(_bash(), _output);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(_shows(tester, 'Edited chat_bubble.dart'), isTrue);
      expect(_shows(tester, _new), isFalse);
      expect(tester.widget<ChatList>(find.byType(ChatList)).compact, isTrue);

      await openAppMenu(tester);
      await pressCompact(tester, 'Steps as lines');
      expect(_shows(tester, _new), isTrue);
      expect(_shows(tester, _output), isTrue);
      expect(tester.widget<ChatList>(find.byType(ChatList)).compact, isFalse,
          reason: 'the mode has to reach the list that builds the bubbles - a '
              'bubble reading the setting itself would not be part of its cache '
              'key');

      // And back, with the settings still open, which is how a setting is tried.
      await pressCompact(tester, 'Steps in full');
      expect(_shows(tester, _new), isFalse);
      expect(find.text('Each tool call is one line. Tap it to open the call'),
          findsOneWidget);
    });

    testWidgets('the busy line keeps its kind and drops the words naming the run',
        (tester) async {
      final (service, _) = await pumpHome(tester);
      service.beginRun();
      // Started and not finished, which is the state the busy row exists for.
      service.start(_bash());
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(
        find.descendant(
            of: find.byType(TurnStatusRow), matching: find.text('working')),
        findsOneWidget,
      );
      expect(
        find.descendant(
            of: find.byType(TurnStatusRow), matching: find.textContaining(_command)),
        findsNothing,
      );

      await openAppMenu(tester);
      await pressCompact(tester, 'Steps as lines');
      expect(
        find.descendant(
            of: find.byType(TurnStatusRow), matching: find.text('bash $_command')),
        findsOneWidget,
      );
    });
  });
}
