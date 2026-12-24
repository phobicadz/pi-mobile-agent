import 'package:flutter/material.dart';
import '../providers/appearance_controller.dart';

/// Native builds do not remember the theme or the chat text size.
///
/// There is nowhere to put them without another dependency. Android and iOS both
/// sandbox the app's writable storage behind a plugin (`path_provider`), and
/// writing to a path from `Platform.environment` works on a desktop and fails on
/// a phone - which is worse than not trying, because it looks like a persistence
/// feature that only works half the time.
///
/// So both choices hold for the session and the next launch starts from the
/// defaults again. The web build, which is the one a phone actually runs this app
/// from, keeps them properly.

Future<ThemeMode?> loadThemeMode() async => null;

void saveThemeMode(ThemeMode mode) {}

Future<AppColorScheme?> loadColorScheme() async => null;

void saveColorScheme(AppColorScheme scheme) {}

Future<double?> loadFontScale() async => null;

void saveFontScale(double scale) {}

Future<double?> loadFileFontScale() async => null;

void saveFileFontScale(double scale) {}

Future<bool?> loadCompactChat() async => null;

void saveCompactChat(bool compact) {}

Future<double?> loadPaneWidth(SizedPane pane) async => null;

void savePaneWidth(SizedPane pane, double? width) {}
