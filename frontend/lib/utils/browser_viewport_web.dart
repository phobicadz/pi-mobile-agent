import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';

import 'canvas_layout.dart';
import 'dom_geometry_web.dart';

/// Ask the browser for the whole screen, and reserve the safe areas it reports.
///
/// Flutter Web writes its own `<meta name="viewport">` and drops the one in
/// `web/index.html`, and the one it writes has no `viewport-fit`. On an iPhone
/// that means the page stops short of the status bar and of the home indicator:
/// the app is full width but not full length. Adding `viewport-fit=cover` asks
/// the page to extend under both.
///
/// Asking is not the same as getting it, and the app cannot assume it: Flutter
/// Web reports no safe areas of its own (`MediaQuery.padding` is empty on the
/// web), so the app has to learn them from the browser and reserve them.
///
/// What it reserves is the part of each safe area that falls *inside* the canvas,
/// and the part of the canvas that the keyboard covers. Both depend on where the
/// canvas is and how tall the engine drew it, so all of it is measured together:
/// see `layOutCanvas`.
ValueNotifier<BrowserInsets?> useBrowserSafeArea() {
  final notifier = ValueNotifier<BrowserInsets?>(null);
  _SafeAreaTracker(notifier).start();
  return notifier;
}

/// Measures once, then again whenever the viewport changes: rotating a phone
/// moves the left/right insets, an iOS browser changes them when a keyboard or a
/// toolbar appears, and a viewport tag edited after load is applied whenever the
/// browser feels like it.
class _SafeAreaTracker extends WidgetsBindingObserver {
  _SafeAreaTracker(this._notifier);

  final ValueNotifier<BrowserInsets?> _notifier;

  void start() {
    try {
      _requestFullViewport();
      _pinDocumentToWindow();
      // The browser applies a viewport change on its own schedule, and the
      // element's position is what the measurement depends on: sample again
      // after it has had the chance to move things.
      Timer(const Duration(milliseconds: 500), _measure);
      Timer(const Duration(seconds: 2), _measure);
    } catch (_) {
      // A browser that will not budge keeps its default viewport configuration.
    }
    _measure();
    WidgetsBinding.instance.addObserver(this);
    _watchVisualViewport();
  }

  /// iOS can slide the page up behind the keyboard without resizing anything, and
  /// Flutter listens for resizes only.
  void _watchVisualViewport() {
    final visual = globalContext['visualViewport'];
    if (visual == null || !visual.isA<JSObject>()) return;
    final measure = ((JSAny? _) => _measure()).toJS;
    for (final event in const ['resize', 'scroll']) {
      (visual as JSObject)
          .callMethod<JSAny?>('addEventListener'.toJS, event.toJS, measure);
    }
  }

  @override
  void didChangeMetrics() => _measure();

  void _measure() {
    try {
      _pinDocumentToWindow();
      final geometry = readPageGeometry();
      final view = PlatformDispatcher.instance.implicitView;
      if (view == null) return;
      final layout = layOutCanvas(
        cssInsets: geometry.cssInsets,
        screenHeight: geometry.innerHeight,
        canvasHeight: view.physicalSize.height / view.devicePixelRatio,
        visibleHeight: geometry.visualHeight,
        visibleTop: geometry.visualOffsetTop,
        scale: geometry.visualScale,
      );
      placeFlutterView(layout.top);
      if (layout.insets != _notifier.value) _notifier.value = layout.insets;
      _resetStrayScrollOffset(geometry);
    } catch (_) {
      // Keep whatever was measured last; a wrong inset is better than none.
    }
  }

  /// Put the visual viewport back at the top of the page when the browser has
  /// moved it.
  ///
  /// iOS does this at both ends of the keyboard's life. Opening it, iOS slides the
  /// page up to bring the field into view, which takes the header off the top of
  /// the screen; the app has made room for the keyboard itself, so there is
  /// nothing left to bring into view. Closing it, iOS leaves an offset of about
  /// the status bar's height (`offsetTop -47` in the samples), and everything on
  /// the page is then 47px lower than its CSS says.
  ///
  /// The page is pinned and has nothing to scroll, so asking the window for
  /// position 0 is exactly a request to undo either; it does nothing when there is
  /// none. Only at scale 1, so a user who pinch-zoomed keeps their pan.
  void _resetStrayScrollOffset(PageGeometry geometry) {
    if (geometry.visualScale > 1.01) return;
    if (geometry.visualOffsetTop.abs() <= 0.5) return;
    globalContext.callMethod<JSAny?>('scrollTo'.toJS, 0.toJS, 0.toJS);
  }
}

/// Flutter's own viewport meta, plus `viewport-fit=cover`.
///
/// Rewriting Flutter's tag rather than adding one to `web/index.html`: the
/// engine removes any tag it finds there and writes its own.
void _requestFullViewport() {
  final document = _global('document');
  final existing = document.callMethod<JSAny?>(
      'querySelector'.toJS, 'meta[name="viewport"]'.toJS);

  JSObject meta;
  if (existing != null && existing.isA<JSObject>()) {
    meta = existing as JSObject;
  } else {
    final head = document['head'];
    if (head == null || !head.isA<JSObject>()) return;
    final created =
        document.callMethod<JSObject>('createElement'.toJS, 'meta'.toJS);
    created['name'] = 'viewport'.toJS;
    (head as JSObject).callMethod<JSAny?>('appendChild'.toJS, created);
    meta = created;
  }

  final current = meta['content'];
  final content = current.isA<JSString>() ? (current as JSString).toDart : '';
  if (content.contains('viewport-fit')) return;
  final updated = content.isEmpty
      ? 'width=device-width, initial-scale=1.0, viewport-fit=cover'
      : '$content, viewport-fit=cover';
  meta['content'] = updated.toJS;
}

/// Size the root element to the window, using the numbers the browser gives for
/// its own window.
///
/// Done from Dart as well as from `web/index.html` for two reasons. An installed
/// app on iOS serves its own cached page shell while re-fetching its code, so a
/// rule written into the HTML can simply not arrive on the phone - which is what
/// the measurements said had happened. And the window changes when a keyboard
/// opens or a phone rotates, which is the same moment the app is already
/// re-measuring everything else.
void _pinDocumentToWindow() {
  final inner = globalContext['innerHeight'];
  if (inner == null || !inner.isA<JSNumber>()) return;
  final height = (inner as JSNumber).toDartDouble.toInt();
  if (height <= 0) return;
  final style = _rootStyle();
  if (style == null) return;
  style['height'] = '${height}px'.toJS;
}

/// Paint the page that sits behind Flutter's canvas.
///
/// On iOS the canvas can end up shorter than the screen it is drawn on, and the
/// space left over is the browser's to paint - white, unless the app says
/// otherwise. Matching the colour the app paints its own bottom edge with is what
/// stops that reading as a band across the bottom of the screen.
void paintPageBehindCanvas(Color colour) {
  final style = _rootStyle();
  if (style == null) return;
  style['background'] = _cssColour(colour).toJS;
}

JSObject? _rootStyle() {
  final document = globalContext['document'];
  if (document == null || !document.isA<JSObject>()) return null;
  final root = (document as JSObject)['documentElement'];
  if (root == null || !root.isA<JSObject>()) return null;
  final style = (root as JSObject)['style'];
  return style != null && style.isA<JSObject>() ? style as JSObject : null;
}

/// A Flutter colour as CSS. Integers rather than the colour's floats, because a
/// page background is the one place an approximation would be visible.
String _cssColour(Color colour) {
  final argb = colour.toARGB32();
  final alpha = (argb >> 24) & 0xff;
  final red = (argb >> 16) & 0xff;
  final green = (argb >> 8) & 0xff;
  final blue = argb & 0xff;
  return alpha == 0xff
      ? 'rgb($red,$green,$blue)'
      : 'rgba($red,$green,$blue,${(alpha / 255).toStringAsFixed(3)})';
}

JSObject _global(String property) {
  final value = globalContext[property];
  if (value == null || !value.isA<JSObject>()) {
    throw StateError('no $property on the page');
  }
  return value as JSObject;
}
