import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/pi_view_model.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/widgets/chat_bubble.dart';
import 'package:pi_mobile_agent/widgets/chat_list.dart';
import 'package:provider/provider.dart';

final _png = base64Encode(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='));

class _Service extends PiService {
  final _events = StreamController<PiEvent>.broadcast();
  final _states = StreamController<PiState>.broadcast();
  int count = 30;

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
  Future<PiSessionStats> getSessionStats() async =>
      PiSessionStats.fromJson(const {});
  @override
  Future<List<Map<String, dynamic>>> loadCurrentHistory() async => [
        for (var i = 0; i < count; i++) ...[
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'question $i'},
              if (i == 3)
                {'type': 'image', 'mimeType': 'image/png', 'data': _png},
            ],
          },
          {
            'role': 'assistant',
            'id': 'a$i',
            'content': [
              {'type': 'text', 'text': 'answer $i ${'and more of it ' * 60}'},
            ],
          },
        ],
      ];

  void emit(Map<String, dynamic> event) =>
      _events.add(PiEvent(type: event['type'] as String, data: event));
}

void main() {
  final theme = ValueNotifier(ThemeData.light());

  Future<(_Service, PiViewModel)> pumpChat(WidgetTester tester,
      {int count = 30}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    theme.value = ThemeData.light();

    final service = _Service()..count = count;
    final viewModel = PiViewModel(piService: service);
    await tester.pumpWidget(
      ChangeNotifierProvider<PiViewModel>.value(
        value: viewModel,
        child: ValueListenableBuilder(
          valueListenable: theme,
          builder: (context, value, _) => MaterialApp(
            theme: value,
            home: const Scaffold(body: ChatList()),
          ),
        ),
      ),
    );
    service._states.add(PiState(cwd: '/r'));
    return (service, viewModel);
  }

  Future<void> idle(WidgetTester tester, [int frames = 150]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  Finder row(String text) => find.byWidgetPredicate(
      (w) => w is ChatBubble && w.message.content.startsWith(text),
      skipOffstage: false);

  ScrollPosition position(WidgetTester tester) =>
      tester.state<ScrollableState>(find.byType(Scrollable).first).position;

  testWidgets('rows above are laid out before anyone scrolls to them',
      (tester) async {
    final (_, viewModel) = await pumpChat(tester);
    await idle(tester, 4);
    expect(row('answer 10 '), findsNothing,
        reason:
            'the fixture has to be long enough for there to be something to '
            'prepare');

    await idle(tester);
    for (var i = 0; i < 30; i++) {
      expect(row('answer $i '), findsOneWidget, reason: 'answer $i');
    }
    expect(
        position(tester).pixels, closeTo(position(tester).maxScrollExtent, 1),
        reason: 'and the chat is still where it was');
    expect(tester.binding.hasScheduledFrame, isFalse,
        reason: 'a phone in a pocket must not be preparing anything');

    viewModel.dispose();
  });

  testWidgets('a row scrolled past is the same row on the way back',
      (tester) async {
    final (_, viewModel) = await pumpChat(tester);
    await idle(tester);
    final before = tester.element(row('answer 29 '));

    position(tester).jumpTo(0);
    await idle(tester, 5);
    position(tester).jumpTo(position(tester).maxScrollExtent);
    await idle(tester, 5);

    expect(tester.element(row('answer 29 ')), same(before));
    viewModel.dispose();
  });

  testWidgets('a row with a picture is not held on to', (tester) async {
    final (_, viewModel) = await pumpChat(tester);
    await idle(tester);
    expect(row('question 2'), findsWidgets);
    expect(
        find.byWidgetPredicate(
            (w) => w is ChatBubble && w.message.images.isNotEmpty,
            skipOffstage: false),
        findsNothing,
        reason: 'decoded at full size, a conversation of screenshots is more '
            'memory than a phone gives a page');
    viewModel.dispose();
  });

  testWidgets('a theme is right on a row by the time it is seen',
      (tester) async {
    final (_, viewModel) = await pumpChat(tester);
    await idle(tester);

    theme.value = ThemeData.dark();
    // Straight up, with the theme still fading and nothing caught up yet.
    await tester.pump(const Duration(milliseconds: 20));
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 500));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    final seen = tester.widgetList<Text>(find.textContaining('answer'));
    expect(seen, isNotEmpty);
    for (final text in seen) {
      expect(text.style!.color, ThemeData.dark().colorScheme.onSurface);
    }

    // And the ones nobody went to look at follow by themselves.
    await idle(tester);
    for (final text in tester
        .widgetList<Text>(find.textContaining('answer', skipOffstage: false))) {
      expect(text.style!.color, ThemeData.dark().colorScheme.onSurface);
    }
    viewModel.dispose();
  });

  testWidgets('a reply arriving does not rebuild the ones before it',
      (tester) async {
    // At the limit of what is kept, where every new message pushes one out and
    // moves all the others up a place.
    final (service, viewModel) = await pumpChat(tester, count: 50);
    await idle(tester);
    final before = tester.widget(row('answer 40 '));
    final element = tester.element(row('answer 40 '));

    service.emit({'type': 'agent_start'});
    service.emit({
      'type': 'message_start',
      'message': {'role': 'assistant', 'id': 'new', 'content': []},
    });
    for (final word in const ['one ', 'two ', 'three ']) {
      service.emit({
        'type': 'message_update',
        'assistantMessageEvent': {'type': 'text_delta', 'delta': word},
      });
      await idle(tester, 3);
    }

    expect(row('one two three'), findsOneWidget);
    expect(tester.widget(row('answer 40 ')), same(before));
    expect(tester.element(row('answer 40 ')), same(element));
    viewModel.dispose();
  });
}
