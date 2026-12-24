import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/providers/pi_view_model.dart';
import 'package:pi_mobile_agent/screens/home_screen.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/utils/responsive.dart';
import 'package:pi_mobile_agent/widgets/chat_bubble.dart';
import 'package:pi_mobile_agent/widgets/chat_list.dart';
import 'package:pi_mobile_agent/widgets/edits_pane.dart';
import 'package:pi_mobile_agent/widgets/sessions_pane.dart';
import 'package:provider/provider.dart';

class _Service extends PiService {
  final _states = StreamController<PiState>.broadcast();

  @override
  Stream<PiEvent> get events => const Stream.empty();
  @override
  Stream<PiState> get stateUpdates => _states.stream;
  @override
  bool get isConnected => true;
  @override
  Future<List<PiModel>> getAvailableModels() async => const [];
  @override
  Future<void> refreshState() async {}
  @override
  Future<PiSessionStats> getSessionStats() async =>
      PiSessionStats.fromJson(const {});
  @override
  Future<List<PiSessionInfo>> listSessions() async => [
        PiSessionInfo(
          path: '/s/1',
          id: '1',
          cwd: '/home/adam/a-directory-with-a-long-name',
          name: 'a session with a name longer than a narrow pane has room for',
          preview: '',
          messageCount: 1234,
          modified: DateTime(2026),
        ),
      ];
  @override
  Future<List<Map<String, dynamic>>> loadCurrentHistory() async => [
        for (var i = 0; i < 12; i++) ...[
          {'role': 'user', 'content': 'prompt $i'},
          {
            'role': 'assistant',
            'id': 'a$i',
            'content': [
              {
                'type': 'text',
                'text': 'reply $i ${'with enough words in it to wrap ' * 12}'
              },
              {
                'type': 'toolCall',
                'id': 'w$i',
                'name': 'write',
                'arguments': {
                  'path': 'lib/a_file_with_a_long_name.dart',
                  'content': 'line\n' * 4321
                },
              },
            ],
          },
          {'role': 'toolResult', 'toolCallId': 'w$i', 'content': 'ok'},
        ],
      ];
}

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<AppearanceController> pumpHome(WidgetTester tester,
      {double width = 1440}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _Service();
    final appearance = AppearanceController();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppearanceController>.value(
        value: appearance,
        child: ChangeNotifierProvider<PiViewModel>(
          create: (_) => PiViewModel(piService: service),
          child: const MaterialApp(home: HomeScreen()),
        ),
      ),
    );
    service._states.add(PiState(cwd: '/repo'));
    await settle(tester);
    return appearance;
  }

  double side(WidgetTester tester) =>
      tester.getSize(find.byType(SessionsPane)).width;
  double edits(WidgetTester tester) =>
      tester.getSize(find.byType(EditsPane)).width;
  double chat(WidgetTester tester) =>
      tester.getSize(find.byType(ChatList)).width;

  Finder sideBar() =>
      find.bySemanticsLabel('Width of the pane beside the chat');
  Finder editsBar() => find.bySemanticsLabel('Width of the edits');

  Future<void> drag(WidgetTester tester, Finder bar, double dx) async {
    await tester.drag(bar, Offset(dx, 0));
    await settle(tester);
  }

  testWidgets('each bar moves with the pointer, whichever side its pane is on',
      (tester) async {
    await pumpHome(tester);
    final (side0, edits0, chat0) = (side(tester), edits(tester), chat(tester));

    await drag(tester, sideBar(), 60);
    expect(side(tester), closeTo(side0 + 60, 0.5));
    expect(edits(tester), edits0);
    expect(chat(tester), closeTo(chat0 - 60, 0.5));

    await drag(tester, editsBar(), 60);
    expect(edits(tester), closeTo(edits0 - 60, 0.5),
        reason: 'its pane is on the right, so to the right is narrower');
    expect(chat(tester), closeTo(chat0, 0.5));
  });

  testWidgets('a pane stops at its limits, and nothing overflows there',
      (tester) async {
    await pumpHome(tester, width: 2000);

    await drag(tester, sideBar(), -900);
    expect(side(tester), 180);
    await drag(tester, editsBar(), 900);
    expect(edits(tester), 280);
    expect(tester.takeException(), isNull);

    await drag(tester, sideBar(), 900);
    expect(side(tester), 500);
    await drag(tester, editsBar(), -900);
    expect(edits(tester), 700);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every pane fits the narrowest side pane', (tester) async {
    await pumpHome(tester, width: 1000);
    await drag(tester, sideBar(), -900);

    for (final place in const ['Files', 'Edits', 'Sessions']) {
      await tester.tap(find.widgetWithText(TextButton, place));
      await settle(tester);
      expect(tester.takeException(), isNull, reason: place);
    }
  });

  testWidgets(
      'the chat is never squeezed out, and a drag never moves the other '
      'pane', (tester) async {
    await pumpHome(tester, width: 1240);
    final edits0 = edits(tester);

    await drag(tester, sideBar(), 900);

    expect(edits(tester), closeTo(edits0, 0.5));
    expect(chat(tester),
        greaterThanOrEqualTo(ResponsiveSizes.chatPaneMinWidth - 8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a width is remembered, and a double-click forgets it',
      (tester) async {
    final appearance = await pumpHome(tester);
    final before = side(tester);
    var saves = 0;
    appearance.addListener(() => saves++);

    await drag(tester, sideBar(), 100);
    expect(appearance.paneWidth(SizedPane.side), closeTo(before + 100, 0.5));
    expect(saves, 1, reason: 'kept where it is let go, not at every pixel');

    await tester.tap(sideBar());
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(sideBar());
    await settle(tester);
    expect(appearance.paneWidth(SizedPane.side), isNull);
    expect(side(tester), before);
  });

  testWidgets('moving a bar does not rebuild the conversation', (tester) async {
    await pumpHome(tester);
    final before = tester.widget(find.byType(ChatBubble).last);

    final gesture = await tester.startGesture(tester.getCenter(sideBar()));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(side(tester), closeTo(380, 0.5));
    expect(tester.widget(find.byType(ChatBubble).last), same(before));

    await gesture.up();
    await settle(tester);
  });

  testWidgets('the newest message stays in view while the chat narrows',
      (tester) async {
    await pumpHome(tester, width: 1700);
    ScrollPosition position() => tester
        .state<ScrollableState>(find
            .descendant(
                of: find.byType(ChatList), matching: find.byType(Scrollable))
            .first)
        .position;
    expect(position().pixels, closeTo(position().maxScrollExtent, 1));

    await drag(tester, editsBar(), -160);
    expect(position().pixels, closeTo(position().maxScrollExtent, 1));

    // And somebody reading further up is left where they are.
    position().jumpTo(300);
    await settle(tester);
    // After settling: the list corrects its height estimates on the way.
    final reading = position().pixels;
    await drag(tester, editsBar(), 80);
    expect(position().pixels, closeTo(reading, 1));
  });

  test('a width chosen in a big window gives way in a small one', () {
    final small =
        ResponsiveSizes.paneWidths(1240, side: 500, edits: 700, hasEdits: true);
    expect(1240 - small.side - small.edits,
        greaterThanOrEqualTo(ResponsiveSizes.chatPaneMinWidth));
    expect(
        small.edits, greaterThanOrEqualTo(ResponsiveSizes.editsPaneMinWidth));

    final big =
        ResponsiveSizes.paneWidths(2000, side: 500, edits: 700, hasEdits: true);
    expect(big, (side: 500.0, edits: 700.0),
        reason: 'and is still what was chosen when there is room again');
  });
}
