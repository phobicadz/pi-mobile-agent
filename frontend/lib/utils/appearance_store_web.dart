import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/material.dart';
import '../providers/appearance_controller.dart';

const _themeKey = 'pi-mobile-agent.theme';
const _colorSchemeKey = 'pi-mobile-agent.colorScheme';
const _fontKey = 'pi-mobile-agent.fontScale';
const _fileFontKey = 'pi-mobile-agent.fileFontScale';
const _compactKey = 'pi-mobile-agent.compactChat';

/// Read back the stored theme, or null when there is none - which is the app
/// following the system, not the app having forgotten.
Future<ThemeMode?> loadThemeMode() async => switch (_read(_themeKey)) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => null,
    };

void saveThemeMode(ThemeMode mode) => _write(
    _themeKey,
    switch (mode) {
      ThemeMode.dark => 'dark',
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
    });

/// Read back the stored color scheme, or null when there is none.
///
/// The stored name is the enum's own, so a new scheme needs no change here -
/// which is the only way a list that lives in an enum stays honest. A name this
/// build does not have (a scheme removed in a later version, a value written by
/// a hand into localStorage) parses to null and the app starts at its default,
/// which is what an unreadable stored value should mean.
Future<AppColorScheme?> loadColorScheme() async {
  final name = _read(_colorSchemeKey);
  if (name == null) return null;
  for (final scheme in AppColorScheme.values) {
    if (scheme.name == name) return scheme;
  }
  return null;
}

void saveColorScheme(AppColorScheme scheme) =>
    _write(_colorSchemeKey, scheme.name);

/// Read back the stored text size, or null when there is none. A value this
/// version cannot read parses to null and the app starts at its default size,
/// which is what an unreadable stored value should mean.
Future<double?> loadFontScale() async => double.tryParse(_read(_fontKey) ?? '');

void saveFontScale(double scale) => _write(_fontKey, scale.toString());

/// The file viewer's text size, stored separately from the chat's: 12px
/// monospace code and chat prose are two different things to read, and a phone
/// usually wants them at different sizes. See `AppearanceController`.
Future<double?> loadFileFontScale() async =>
    double.tryParse(_read(_fileFontKey) ?? '');

void saveFileFontScale(double scale) => _write(_fileFontKey, scale.toString());

/// Whether this browser last had the compact chat view on.
///
/// Stored as `1`/`0` rather than a word, because it is the only boolean here
/// and a boolean read back from a string is the one place a typo becomes a
/// silent default. Anything unrecognised is null, which means the default - the
/// same rule every other value here follows.
Future<bool?> loadCompactChat() async => switch (_read(_compactKey)) {
      '1' => true,
      '0' => false,
      _ => null,
    };

void saveCompactChat(bool compact) => _write(_compactKey, compact ? '1' : '0');

String _paneKey(SizedPane pane) => 'pi-mobile-agent.paneWidth.${pane.name}';

/// Read back how wide a pane was dragged. Anything that is not a real width -
/// `double.tryParse` accepts "NaN" and "Infinity" - is the default.
Future<double?> loadPaneWidth(SizedPane pane) async {
  final width = double.tryParse(_read(_paneKey(pane)) ?? '');
  return width != null && width.isFinite ? width : null;
}

/// An empty value parses to null, which is what a pane put back to its own width
/// should read as.
void savePaneWidth(SizedPane pane, double? width) =>
    _write(_paneKey(pane), width?.toString() ?? '');

/// Storage can be refused outright (private mode, blocked cookies), and an app
/// that throws on startup over its text size is not an app - one that falls back
/// to its default is.
String? _read(String key) {
  try {
    final storage = globalContext['localStorage'];
    if (storage == null || !storage.isA<JSObject>()) return null;
    final value =
        (storage as JSObject).callMethod<JSAny?>('getItem'.toJS, key.toJS);
    return value != null && value.isA<JSString>()
        ? (value as JSString).toDart
        : null;
  } catch (_) {
    return null;
  }
}

void _write(String key, String value) {
  try {
    final storage = globalContext['localStorage'];
    if (storage == null || !storage.isA<JSObject>()) return;
    (storage as JSObject)
        .callMethod<JSAny?>('setItem'.toJS, key.toJS, value.toJS);
  } catch (_) {
    // The choice still applies for this session; only remembering it failed.
  }
}
