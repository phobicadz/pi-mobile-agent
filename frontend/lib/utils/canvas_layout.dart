import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// What the browser covers of the app: the safe areas, and the on-screen
/// keyboard.
@immutable
class BrowserInsets {
  const BrowserInsets({this.safeArea = EdgeInsets.zero, this.keyboard});

  final EdgeInsets safeArea;

  /// How much of the bottom of the canvas the keyboard covers, or null where that
  /// could not be measured and Flutter's own figure has to do.
  final double? keyboard;

  @override
  bool operator ==(Object other) =>
      other is BrowserInsets &&
      other.safeArea == safeArea &&
      other.keyboard == keyboard;

  @override
  int get hashCode => Object.hash(safeArea, keyboard);

  @override
  String toString() => 'BrowserInsets($safeArea, keyboard: $keyboard)';
}

/// Where Flutter's canvas goes on the screen, and what is covered of it there.
///
/// Worked out from how tall the canvas *is* rather than from how tall it ought to
/// be, because that is the engine's choice and it has changed. On an iPhone with
/// the app on its home screen, Flutter up to 3.47 drew the screen less the status
/// bar (879 of 926), and from 3.50 draws all of it. A canvas placed for the one
/// and drawn by the other hangs 47px off the bottom of the screen: the prompt is
/// typed behind the keyboard, and the header stands under a second status bar.
///
/// The keyboard is measured against the canvas for the same reason. Flutter
/// reports the height the keyboard takes, which is only where the canvas is
/// covered from when the canvas begins at the top of what can be seen - and iOS
/// slides the page up under the keyboard without telling it.
///
/// All of it in CSS pixels. [screenHeight] is `window.innerHeight`, which on iOS
/// a keyboard leaves alone; [visibleTop] and [visibleHeight] are the visual
/// viewport, which is the part it shrinks and moves.
({double top, BrowserInsets insets}) layOutCanvas({
  required EdgeInsets cssInsets,
  required double screenHeight,
  required double canvasHeight,
  required double visibleHeight,
  required double visibleTop,
  required double scale,
}) {
  // A canvas shorter than the screen is short by the status bar, so it starts
  // below it. Never further down than that: a canvas short for another reason
  // belongs at the top.
  final top = (screenHeight - canvasHeight).clamp(0.0, cssInsets.top);
  final bottom = top + canvasHeight;

  // Zooming in shrinks the visible part too, and that is not a keyboard. A
  // negative offset is the browser's own slip - see `_resetStrayScrollOffset`.
  final measurable = visibleHeight > 0 && scale <= 1.01;
  final covered = bottom - (math.max(0, visibleTop) + visibleHeight);

  return (
    top: top,
    insets: BrowserInsets(
      safeArea: EdgeInsets.only(
        top: cssInsets.top - top,
        left: cssInsets.left,
        right: cssInsets.right,
        bottom: (bottom - (screenHeight - cssInsets.bottom))
            .clamp(0.0, cssInsets.bottom),
      ),
      // Less than a pixel is rounding.
      keyboard: !measurable ? null : (covered < 1 ? 0 : covered),
    ),
  );
}

/// [media] with what the browser covers in place of what Flutter reported.
///
/// In place of, not on top of: Flutter used to report no safe areas on the web
/// and from 3.50 reports the same ones this app measures, so adding the two
/// reserves the status bar twice.
MediaQueryData withBrowserInsets(MediaQueryData media, BrowserInsets insets) {
  final keyboard = insets.keyboard ?? media.viewInsets.bottom;
  return media.copyWith(
    viewPadding: insets.safeArea,
    viewInsets: media.viewInsets.copyWith(bottom: keyboard),
    // What the keyboard covers already is not covered twice.
    padding: insets.safeArea
        .copyWith(bottom: math.max(0, insets.safeArea.bottom - keyboard)),
  );
}
