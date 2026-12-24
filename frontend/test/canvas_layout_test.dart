import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/main.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/providers/appearance_controller.dart';
import 'package:pi_mobile_agent/services/pi_service.dart';
import 'package:pi_mobile_agent/utils/canvas_layout.dart';
import 'package:pi_mobile_agent/widgets/pane_header.dart';
import 'package:provider/provider.dart';

/// An iPhone with the app on its home screen, as measured: 926 tall, 47 of it
/// status bar and 34 of it home indicator.
const _screen = 926.0;
const _notched = EdgeInsets.only(top: 47, bottom: 34);

/// The two heights the engine has drawn the canvas at on that phone.
const _canvases = {'3.47': 879.0, '3.50': 926.0};

({double top, BrowserInsets insets}) _layOut({
  required double canvas,
  double visible = _screen,
  double offset = 0,
  double scale = 1,
  EdgeInsets css = _notched,
}) =>
    layOutCanvas(
      cssInsets: css,
      screenHeight: _screen,
      canvasHeight: canvas,
      visibleHeight: visible,
      visibleTop: offset,
      scale: scale,
    );

class _Service extends PiService {
  @override
  Stream<PiState> get stateUpdates => const Stream.empty();
  @override
  Stream<PiEvent> get events => const Stream.empty();
  @override
  Future<List<PiModel>> getAvailableModels() async => const [];
  @override
  bool get isConnected => true;
}

void main() {
  for (final MapEntry(key: version, value: canvas) in _canvases.entries) {
    group('the canvas of Flutter $version', () {
      test('ends at the bottom of the screen, clear of both bars', () {
        final (:top, :insets) = _layOut(canvas: canvas);
        expect(top + canvas, _screen);
        expect(top + insets.safeArea.top, 47,
            reason: 'the status bar is kept clear of once, whether by where the '
                'canvas starts or by what is reserved in it');
        expect(insets.safeArea.bottom, 34);
        expect(insets.keyboard, 0);
      });

      test('is covered from where the keyboard starts', () {
        const keyboard = 336.0;
        for (final offset in const [0.0, 47.0, 200.0]) {
          final (:top, :insets) = _layOut(
              canvas: canvas, visible: _screen - keyboard, offset: offset);
          expect(top + canvas - insets.keyboard!, _screen - keyboard + offset,
              reason: 'what is left of the canvas ends exactly where the visible '
                  'part of the page does, however far iOS has slid it');
        }
      });

      testWidgets('leaves the prompt above the keyboard, on the screen itself',
          (tester) async {
        const keyboardTop = 590.0;
        tester.view.physicalSize = Size(428, canvas);
        tester.view.devicePixelRatio = 1;
        // What each engine reports for itself: 3.50 has safe areas of its own,
        // and neither of them allows for where the canvas is.
        tester.view.viewInsets = FakeViewPadding(bottom: canvas - keyboardTop);
        if (version == '3.50') {
          tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
          tester.view.padding = const FakeViewPadding(top: 47);
        }
        addTearDown(tester.view.reset);

        final layout = _layOut(canvas: canvas, visible: keyboardTop);
        await tester.pumpWidget(
          ChangeNotifierProvider<AppearanceController>(
            create: (_) => AppearanceController(),
            child: MyApp(
              service: _Service(),
              safeArea: ValueNotifier<BrowserInsets?>(layout.insets),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final field = tester.getRect(find.byType(TextField));
        expect(layout.top + field.bottom, keyboardTop - 10);
        expect(
            layout.top + tester.getRect(find.byType(PaneHeader).first).top, 47,
            reason: 'one status bar down, not two');
      });
    });
  }

  test('a pinch-zoom is not a keyboard', () {
    expect(_layOut(canvas: _screen, visible: 463, scale: 2).insets.keyboard,
        isNull,
        reason: 'it makes the visible part smaller as well, and the app must not '
            'fold itself up because somebody looked closer');
  });

  test('the offset iOS leaves behind is not one either', () {
    expect(_layOut(canvas: 879, offset: -47).insets.keyboard, 0);
  });

  test('a page with no safe areas is left alone', () {
    final layout = _layOut(canvas: _screen, css: EdgeInsets.zero);
    expect(layout.top, 0);
    expect(layout.insets, const BrowserInsets(keyboard: 0));
  });
}
