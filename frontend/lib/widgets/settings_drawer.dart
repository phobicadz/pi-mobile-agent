import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/appearance_controller.dart';
import '../providers/pi_view_model.dart';

/// Everything about the app that is not a place in it: how it looks, whether it
/// says when Pi is done, and whether it is connected to anything.
///
/// Spelled out rather than left to icons, because each of these is a state as
/// well as a control and a row has room to say which one it is in.
class SettingsDrawer extends StatelessWidget {
  const SettingsDrawer({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer2<PiViewModel, AppearanceController>(
      builder: (_, viewModel, appearance, __) {
        final theme = Theme.of(context);
        // Read from the theme rather than the platform: under ThemeMode.system
        // the two agree, but once a choice has been made the platform still
        // reports what the phone is set to, which is not what is on the screen.
        final showingDark = theme.brightness == Brightness.dark;
        final directoryLabel = viewModel.workingDirectoryDisplay ??
            viewModel.workingDirectory ??
            '';

        return Drawer(
          child: SafeArea(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                DrawerHeader(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.smart_toy,
                              color: theme.colorScheme.onSurfaceVariant),
                          const SizedBox(width: 8),
                          Text('Pi Agent',
                              style: theme.textTheme.titleMedium?.copyWith(
                                  color: theme.colorScheme.onSurface)),
                        ],
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: viewModel.isConnected
                                  ? Colors.green
                                  : Colors.red,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            viewModel.isConnected
                                ? 'Connected'
                                : 'Disconnected',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                      if (directoryLabel.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            directoryLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text('Appearance',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
                ),
                ListTile(
                  // The icon shows what is on the screen, because that is the
                  // only thing this control can truthfully act on: it moves away
                  // from whatever is currently being rendered.
                  leading:
                      Icon(showingDark ? Icons.light_mode : Icons.dark_mode),
                  title: Text(showingDark
                      ? 'Switch to light mode'
                      : 'Switch to dark mode'),
                  // Left open on purpose: the colours change behind the menu, so
                  // the effect is visible while the other appearance settings are
                  // still being chosen.
                  onTap: () => appearance.toggleTheme(theme.brightness),
                ),
                ListTile(
                  leading: const Icon(Icons.palette),
                  title: const Text('Color scheme'),
                  subtitle: Text(appearance.colorScheme.displayName),
                  onTap: () {
                    showModalBottomSheet(
                      context: context,
                      // Thirteen schemes is a long list, and the default sheet is
                      // capped at nine sixteenths of the screen. A picker where
                      // most of what you are choosing is below the fold is a list
                      // you scroll through blind, so this one takes the height
                      // there actually is - up to most of it, leaving the app
                      // visible behind it.
                      isScrollControlled: true,
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
                      ),
                      builder: (context) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        // The list has to scroll: thirteen named schemes, four
                        // of them with a sentence under them, is taller than a
                        // phone's sheet, and a scheme nobody can reach is a
                        // scheme that cannot be chosen.
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(
                                    top: 8, bottom: 2, left: 4, right: 4),
                                child: Text('Choose a color scheme',
                                    style: theme.textTheme.titleMedium),
                              ),
                              // What the choice reaches, said before picking rather
                              // than after. One line on purpose: this picker is
                              // judged by how much of the list a phone shows at
                              // once, and a sentence costs rows.
                              Padding(
                                padding: const EdgeInsets.only(
                                    bottom: 4, left: 4, right: 4),
                                child: Text(
                                  'Applies to the chat, its code and the file viewer.',
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                              // Compact rows: thirteen schemes is the list this
                              // picker has, and how much of it fits at once is what
                              // it is judged by.
                              ...AppColorScheme.values.map((scheme) => ListTile(
                                    visualDensity: VisualDensity.compact,
                                    leading: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: scheme.seedColor,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    title: Text(scheme.displayName),
                                    // Some choices need a sentence with them. The
                                    // swatch cannot say that a palette is dark
                                    // only, and picking one to find that out is a
                                    // worse way to learn it.
                                    subtitle: scheme.note == null
                                        ? null
                                        : Text(scheme.note!),
                                    trailing: appearance.colorScheme == scheme
                                        ? Icon(Icons.check,
                                            color: theme.colorScheme.primary)
                                        : null,
                                    onTap: () {
                                      appearance.setColorScheme(scheme);
                                      Navigator.pop(context);
                                    },
                                  )),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.text_fields),
                  title: const Text('Chat text size'),
                  subtitle: Text(
                      '${(appearance.fontScale * 100).round()}% of the size the chat was designed at'),
                  // Text size for the chat only; the menu and the rest of the
                  // interface keep their own sizes.
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.text_decrease),
                        tooltip: appearance.canDecreaseFont
                            ? 'Smaller chat text'
                            : 'This is the smallest chat text',
                        onPressed: appearance.canDecreaseFont
                            ? () => appearance.changeFont(larger: false)
                            : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.text_increase),
                        tooltip: appearance.canIncreaseFont
                            ? 'Larger chat text'
                            : 'This is the largest chat text',
                        onPressed: appearance.canIncreaseFont
                            ? () => appearance.changeFont(larger: true)
                            : null,
                      ),
                    ],
                  ),
                ),
                ListTile(
                  // The icon is the state the chat is in, same as the
                  // notifications row: the menu is readable before anything is
                  // pressed.
                  leading: Icon(appearance.compactChat
                      ? Icons.view_compact
                      : Icons.view_day),
                  title: Text(appearance.compactChat
                      ? 'Steps as lines'
                      : 'Steps in full'),
                  subtitle: Text(appearance.compactChat
                      ? 'Each tool call is one line. Tap it to open the call'
                      : 'Tool calls show the command, its arguments and its full output'),
                  trailing: Switch(
                    value: appearance.compactChat,
                    onChanged: (value) => appearance.setCompactChat(value),
                  ),
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text('Notifications',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
                ),
                ListTile(
                  // The icon is the state the switch is in, so the row can be
                  // read at a glance before anything is pressed.
                  leading: Icon(viewModel.notificationsEnabled
                      ? Icons.notifications_active
                      : Icons.notifications_off),
                  title: Text(viewModel.notificationsEnabled
                      ? 'Notify me when the agent finishes'
                      : 'No notice when the agent finishes'),
                  // Said plainly what turning it off costs, and what it actually
                  // reaches: the same switch silences the Home Assistant push the
                  // agent's own extension sends, not just this line in the chat.
                  subtitle: Text(viewModel.notificationsEnabled
                      ? 'A notice when a run ends, here and on your phone'
                      : 'No notice when a run ends, here or on your phone'),
                  // A Switch rather than a tap-anywhere row: this row is a
                  // setting with two states, not an action, and the switch is the
                  // part that says which one it is in.
                  trailing: Switch(
                    value: viewModel.notificationsEnabled,
                    onChanged: viewModel.setNotificationsEnabled,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
