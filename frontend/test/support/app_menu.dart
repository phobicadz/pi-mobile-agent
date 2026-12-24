import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Open the settings, and let the drawer finish opening.
///
/// The pump loop instead of `pumpAndSettle` because the drawer animates while
/// the chat behind it may be animating too, and a settle that never arrives is
/// a timeout that says nothing about the thing being tested.
Future<void> openAppMenu(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.tune));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The menu row that offers [icon].
///
/// A row with nothing to do is a row that is switched off, so tests can read
/// `onTap == null` as the control being closed rather than missing.
Finder menuRow(IconData icon) =>
    find.ancestor(of: find.byIcon(icon), matching: find.byType(ListTile));

/// Scroll the menu until [target] is on screen.
///
/// The menu is a list, and a test window is not a phone tall enough to show all
/// of it at once; tapping a row that is below the fold taps whatever is at that
/// point on the screen instead, which is a silent way to test nothing.
Future<void> scrollMenuIntoView(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    240,
    scrollable: find
        .descendant(of: find.byType(Drawer), matching: find.byType(Scrollable))
        .first,
  );
  await tester.pump();
}

/// Tap a menu row and let the sheet it opens appear.
Future<void> tapMenuRow(WidgetTester tester, IconData icon) async {
  final row = menuRow(icon);
  await scrollMenuIntoView(tester, row);
  await tester.tap(row);
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The switch in the menu row whose title is exactly [title].
///
/// The menu has more than one switch now - the notice and the chat's compact
/// view - so `find.byType(Switch)` is not a control, it is whichever row the
/// menu happened to build first, and a tap on it presses the wrong setting.
/// A row's title is what a person reads to know which switch they are about to
/// move, so it is what the test reads too.
///
/// [title] is the state-dependent wording these rows use, which means the caller
/// names the state it expects to find - and a row that failed to change when it
/// was pressed fails to be found at all, which is the right way to fail.
Finder menuSwitch(String title) => find.descendant(
    of: find.widgetWithText(ListTile, title), matching: find.byType(Switch));

/// Go to one of the app's places by its tab: Chat, Edits, Files or Sessions.
Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(find.descendant(
      of: find.byType(NavigationBar), matching: find.text(label)));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> openFileBrowser(WidgetTester tester) => openTab(tester, 'Files');

Future<void> openSessionPicker(WidgetTester tester) =>
    openTab(tester, 'Sessions');

/// The row of a saved session, by the title it shows. The chat's header carries
/// the live session's name too, so a row has to be asked for as a row.
Finder sessionRow(String title) => find.widgetWithText(ListTile, title);

/// Open the menu on a session's row, which is where it is renamed or deleted.
Future<void> openSessionMenu(WidgetTester tester, String title) async {
  await tester.tap(find.descendant(
      of: sessionRow(title), matching: find.byIcon(Icons.more_vert)));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
