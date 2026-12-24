import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/appearance_controller.dart';
import '../providers/pi_view_model.dart';
import '../utils/prompt_reference.dart';
import '../utils/responsive.dart';
import '../utils/tool_step.dart' show baseName;
import '../widgets/chat_list.dart';
import '../widgets/composer.dart';
import '../widgets/context_meter.dart';
import '../widgets/edits_pane.dart';
import '../widgets/file_browser.dart';
import '../widgets/model_selector.dart';
import '../widgets/pane_header.dart';
import '../widgets/sessions_pane.dart';
import '../widgets/settings_drawer.dart';

/// The places in the app, in the order the tab bar shows them.
enum Place { chat, edits, files, sessions }

/// The app: a conversation, what it changed, where it happens, and the others.
///
/// One screen with four places in it. On a phone they are tabs. On a wide window
/// the chat stays on screen and the others stand beside it, because there the
/// reason to hide them - no room - is gone.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _chatKey = GlobalKey<ChatListState>();
  final _inputController = TextEditingController();
  final _inputFocus = FocusNode();

  /// The tab on a narrow window, and the pane beside the chat on a wide one.
  /// Kept apart because the chat is a tab and never a side pane: a window dragged
  /// from one shape to the other should come back to where each was.
  Place _tab = Place.chat;
  Place _side = Place.sessions;

  /// Panes that have been looked at. Each one asks the backend for something the
  /// moment it is mounted, so it is not mounted until somebody goes there - and
  /// then it is kept, so going back finds it as it was left.
  final Set<Place> _visited = {};

  /// Set when a send on a physical keyboard takes focus away, so the field gets
  /// it back when the run ends rather than on every idle rebuild. Cleared once.
  /// Never set on a touch platform, where focus would mean an on-screen
  /// keyboard landing over the reply that just finished.
  bool _refocusAfterRun = false;

  /// A prompt this screen sent is still running.
  ///
  /// The notice is armed by sending, not by watching the busy flag flip: a run
  /// can end without the user asking for one (a reconnect settling the state,
  /// a session being restored) and those are not things to announce.
  bool _awaitingRunEnd = false;

  /// The view model this State is listening to, so the listener can be detached
  /// from the same instance it was attached to.
  PiViewModel? _observed;

  /// Whether this is a context with a physical keyboard: a desktop, or a desktop
  /// browser (on the web `defaultTargetPlatform` reports the browser's OS).
  ///
  /// Two things depend on it, and they depend on it for the same reason - on a
  /// touch platform focus *is* the on-screen keyboard, so giving focus away is
  /// not a neutral act there.
  static bool get _physicalKeyboardExpected => const {
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }.contains(defaultTargetPlatform);

  /// Room for the chat and one pane beside it.
  bool get _wide => ResponsiveSizes.isDesktop(MediaQuery.sizeOf(context).width);

  /// Room for the edits as well, with the chat still a readable width between.
  bool get _threePanes =>
      MediaQuery.sizeOf(context).width >= ResponsiveSizes.threePaneMinWidth;

  bool get _chatVisible => _wide || _tab == Place.chat;

  @override
  void initState() {
    super.initState();
    if (_physicalKeyboardExpected) {
      // A Focus/Shortcuts wrapper would only work while something inside the
      // app holds focus, and the prompt field swallows PageUp/PageDown as text
      // navigation - the chat would scroll some of the time and not others.
      // A keyboard handler makes the two keys mean the same thing everywhere.
      HardwareKeyboard.instance.addHandler(_scrollChatWithPageKeys);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribed rather than watched in `build`: the view model notifies for
    // every streamed token, and a `watch` here would rebuild the whole screen -
    // every pane of it - at that rate.
    final viewModel = context.read<PiViewModel>();
    if (identical(viewModel, _observed)) return;
    _observed?.removeListener(_onViewModelChanged);
    _observed = viewModel;
    viewModel.addListener(_onViewModelChanged);
  }

  /// Notice the run this screen asked for coming to an end.
  ///
  /// Fires on the view model's own update, which is not necessarily between
  /// frames, so what it does is deferred to the frame after: the chat has to have
  /// taken the reply in before something points at it.
  void _onViewModelChanged() {
    final viewModel = _observed;
    if (viewModel == null || viewModel.isLoading) return;

    // Only ever asked for where a physical keyboard makes it free: on a phone the
    // run ending is exactly when the user came back to read the reply, and asking
    // for focus there brings the on-screen keyboard straight back up over it.
    if (_refocusAfterRun) {
      _refocusAfterRun = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _chatVisible) _inputFocus.requestFocus();
      });
    }

    if (!_awaitingRunEnd) return;
    _awaitingRunEnd = false;
    // Read from the view model rather than anything held here: the notice this
    // switch gates is mostly not the app's - the Pi extension sends a Home
    // Assistant push for the same event, and both follow the backend's setting.
    if (!viewModel.notificationsEnabled) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          // Floating rather than full-width: the notice is about the reply above
          // it, and a bar stapled to the bottom of the screen covers the send
          // field, which is where the next prompt is being typed.
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 4),
          content: Text('Agent finished'),
        ),
      );
    });
  }

  /// Scrolls the chat a viewport per press. Handing the key back as unhandled
  /// when the chat cannot move keeps the browser's own paging behaviour.
  bool _scrollChatWithPageKeys(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final forward = event.logicalKey == LogicalKeyboardKey.pageDown;
    if (!forward && event.logicalKey != LogicalKeyboardKey.pageUp) return false;
    // A chat behind another tab must not move.
    if (!_chatVisible) return false;
    if (!(ModalRoute.of(context)?.isActive ?? true)) return false;
    return _chatKey.currentState?.scrollByPage(forward: forward) ?? false;
  }

  void _sendPrompt() {
    final viewModel = context.read<PiViewModel>();
    if (viewModel.isLoading || _inputController.text.trim().isEmpty) return;
    viewModel.submitPrompt(_inputController.text);
    _inputController.clear();
    viewModel.setUserInput('');
    // Tapping the send button already dismissed the on-screen keyboard, because
    // focus went to the button. Enter never got the same treatment: the field
    // kept focus, so the keyboard stayed up over the reply the user had just
    // sent. On a touch platform releasing focus *is* hiding the keyboard, which
    // is what the two buttons should mean. On a physical keyboard there is no
    // keyboard to hide, and holding focus is what lets the next prompt be typed
    // while the agent is still working - so there the field keeps focus and the
    // run that ends asks for it back.
    if (_physicalKeyboardExpected) {
      _refocusAfterRun = true;
    } else {
      _inputFocus.unfocus();
    }
    // Arm the notice for this run. Set here rather than inferred from the busy
    // flag going true, so a run the app did not start is never announced.
    _awaitingRunEnd = true;
    _chatKey.currentState?.stickToBottom();
  }

  void _stop() {
    // Stopping a run is not a run finishing: the person pressing stop is the one
    // who already knows it ended.
    _awaitingRunEnd = false;
    context.read<PiViewModel>().abortCurrentTask();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_scrollChatWithPageKeys);
    _observed?.removeListener(_onViewModelChanged);
    _inputController.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _show(Place place) => setState(() {
        if (_wide) {
          if (place != Place.chat) _side = place;
        } else {
          _tab = place;
        }
      });

  void _showChat() => _show(Place.chat);

  /// Start a fresh chat in the directory Pi is already working in. Nothing is
  /// deleted: the conversation being left behind is still in the list.
  Future<void> _startNewSession() async {
    await context.read<PiViewModel>().startNewSession();
    if (!mounted) return;
    _inputController.clear();
    _chatKey.currentState?.stickToBottom();
  }

  /// Put a file, or a `path:line` in one, into the prompt field.
  ///
  /// Then go there: a reference inserted into a field that is not on screen is
  /// one the user has to trust, and that field is where the sentence was being
  /// written before the file was opened.
  void _useReferenceInPrompt(String reference) {
    final existing = _inputController.value;
    final inserted = insertReferenceIntoPrompt(
      text: existing.text,
      selection: existing.selection.isValid
          ? existing.selection
          : TextSelection.collapsed(offset: existing.text.length),
      reference: reference,
    );

    _inputController.value = TextEditingValue(
      text: inserted.text,
      selection: TextSelection.collapsed(offset: inserted.caret),
    );
    // Setting `.value` does not go through `onChanged`, and the view model keeps
    // the draft prompt for its own reasons - a draft lost on a session switch is
    // the user's typing thrown away.
    context.read<PiViewModel>().setUserInput(inserted.text);

    _showChat();
    // The field is not focusable until the tab it is on is the one on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final connected = context.select<PiViewModel, bool>((vm) => vm.isConnected);
    final wide = _wide;
    final threePanes = _threePanes;

    // The edits have a pane of their own when there is room for one, so the side
    // cannot be showing them too.
    final side = threePanes && _side == Place.edits ? Place.sessions : _side;
    // Nothing to ask before there is anybody to answer. A pane already on screen
    // stays there through a dropped connection.
    //
    // Beside the chat a pane is there without being asked for, so it waits its
    // turn: listing the sessions reads every saved file, the backend answers one
    // thing at a time, and asking for that first held up the conversation itself.
    // By the time there is a state, the chat has asked for what it needs.
    final chatAsked =
        context.select<PiViewModel, bool>((vm) => vm.state != null);
    if (connected && (!wide || chatAsked)) _visited.add(wide ? side : _tab);

    return Scaffold(
      key: _scaffoldKey,
      // From the side its button is on.
      drawer: wide ? const SettingsDrawer() : null,
      endDrawer: wide ? null : const SettingsDrawer(),
      bottomNavigationBar: wide ? null : _tabBar(),
      body: SafeArea(
        bottom: false,
        child: wide
            ? Row(
                children: [
                  SizedBox(
                    width: ResponsiveSizes.sidePaneWidth,
                    child: _sidePane(side, withEdits: !threePanes),
                  ),
                  Expanded(child: _chatPane(reviewEdits: !threePanes)),
                  if (threePanes)
                    Container(
                      width: ResponsiveSizes.editsPaneWidth(
                          MediaQuery.sizeOf(context).width),
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(
                              color:
                                  Theme.of(context).colorScheme.outlineVariant),
                        ),
                      ),
                      child: EditsPane(onUseInPrompt: _useReferenceInPrompt),
                    ),
                ],
              )
            : Column(
                children: [
                  // Above whichever tab is open: a session that could not be
                  // deleted fails while the chat is out of sight.
                  if (_tab != Place.chat) const _ErrorBanner(),
                  Expanded(
                    child: IndexedStack(
                      index: _tab.index,
                      sizing: StackFit.expand,
                      children: [
                        for (final place in Place.values)
                          place == Place.chat
                              ? _chatPane(reviewEdits: true)
                              : _pane(place, active: place == _tab),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _pane(Place place, {required bool active}) {
    if (!_visited.contains(place)) return const SizedBox.shrink();
    return switch (place) {
      Place.edits => EditsPane(onUseInPrompt: _useReferenceInPrompt),
      Place.sessions => SessionsPane(
          active: active,
          onOpened: _showChat,
          onNewSession: _startNewSession,
          titled: !_wide,
        ),
      Place.files => Selector<PiViewModel, String?>(
          selector: (_, viewModel) => viewModel.workingDirectory,
          builder: (context, cwd, _) => FileBrowser(
            // Opens on the directory Pi works in, so when that changes - a
            // resumed session goes back to its own - it opens again.
            key: ValueKey(cwd),
            active: active,
            onDirectorySet: _showChat,
            onUseInPrompt: _useReferenceInPrompt,
          ),
        ),
      Place.chat => const SizedBox.shrink(),
    };
  }

  // ---------------------------------------------------------------------------
  // Narrow: tabs
  // ---------------------------------------------------------------------------

  Widget _tabBar() {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);

    NavigationDestination tab(IconData icon, IconData selected, String label,
            {Widget Function(Widget icon)? badge}) =>
        NavigationDestination(
          icon: badge == null ? Icon(icon) : badge(Icon(icon)),
          selectedIcon: badge == null
              ? Icon(selected, color: scheme.onPrimaryContainer)
              : badge(Icon(selected, color: scheme.onPrimaryContainer)),
          label: label,
        );

    return MediaQuery(
      // The band under the home indicator is a swipe zone, not a dead one, so
      // the bar reaches a little way into it instead of standing a whole inset
      // above it.
      data: media.copyWith(
        padding: media.padding.copyWith(
          // The notch is at the other end of the screen from this bar.
          top: 0,
          bottom: (media.padding.bottom - ResponsiveSizes.inputBottomDip)
              .clamp(0.0, double.infinity),
        ),
      ),
      child: NavigationBar(
        height: 64,
        indicatorColor: scheme.primaryContainer,
        selectedIndex: _tab.index,
        onDestinationSelected: (index) => _show(Place.values[index]),
        destinations: [
          tab(Icons.chat_bubble_outline, Icons.chat_bubble, 'Chat'),
          tab(
            Icons.difference_outlined,
            Icons.difference,
            'Edits',
            badge: (icon) => SessionEditsBuilder(
              builder: (context, edits) => Badge.count(
                count: edits.length,
                isLabelVisible: edits.isNotEmpty,
                backgroundColor: scheme.primary,
                textColor: scheme.onPrimary,
                child: icon,
              ),
            ),
          ),
          tab(Icons.folder_outlined, Icons.folder, 'Files'),
          tab(Icons.history, Icons.history, 'Sessions'),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Wide: the pane beside the chat
  // ---------------------------------------------------------------------------

  Widget _sidePane(Place side, {required bool withEdits}) {
    final scheme = Theme.of(context).colorScheme;
    final places = [
      Place.sessions,
      Place.files,
      if (withEdits) Place.edits,
    ];

    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
            child: Row(
              children: [
                for (final place in places)
                  Expanded(
                    child: Semantics(
                      selected: place == side,
                      child: TextButton(
                        onPressed: () => _show(place),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          foregroundColor: place == side
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant,
                          backgroundColor:
                              place == side ? scheme.primaryContainer : null,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        child: Text(switch (place) {
                          Place.sessions => 'Sessions',
                          Place.files => 'Files',
                          Place.edits => 'Edits',
                          Place.chat => 'Chat',
                        }),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: places.indexOf(side),
              sizing: StackFit.expand,
              children: [
                for (final place in places) _pane(place, active: place == side),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: ListTile(
              dense: true,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              leading: const Icon(Icons.tune, size: 20),
              title: const Text('Settings', style: TextStyle(fontSize: 14)),
              onTap: () => _scaffoldKey.currentState?.openDrawer(),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // The chat
  // ---------------------------------------------------------------------------

  Widget _chatPane({required bool reviewEdits}) {
    // Watched here rather than read deeper in the tree: the chat has to rebuild
    // when the text size changes, and this is what hands the size to it. The
    // chat list is a StatefulWidget behind a GlobalKey, so its scroll position
    // and widened messages survive the rebuild - and the move from a tab to a
    // pane when the window is resized.
    final appearance = context.watch<AppearanceController>();
    final (connected, resuming) = context.select<PiViewModel, (bool, bool)>(
        (vm) => (vm.isConnected, vm.resumingSession));

    return Column(
      children: [
        _chatHeader(),
        if (!connected)
          Expanded(
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    'Connecting to Pi Backend...',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ],
              ),
            ),
          )
        else ...[
          const _ErrorBanner(),
          // The busy state for restoring a saved conversation is laid over the
          // chat rather than put in its place. What is on screen is about to be
          // swapped for the restored conversation, and swapping it for a spinner
          // would read as the app going blank.
          Expanded(
            child: Stack(
              children: [
                ChatList(
                  key: _chatKey,
                  fontScale: appearance.fontScale,
                  compact: appearance.compactChat,
                  onReviewEdits: reviewEdits ? () => _show(Place.edits) : null,
                ),
                if (resuming) const _ResumeOverlay(),
              ],
            ),
          ),
          Composer(
            controller: _inputController,
            focusNode: _inputFocus,
            onSend: _sendPrompt,
            onStop: _stop,
          ),
        ],
      ],
    );
  }

  /// Which conversation this is and which model is in it.
  ///
  /// Where it happens has a place of its own now, so the header is left with the
  /// two things that belong to the conversation - and with the directory's name
  /// standing in for a session that has none, rather than a placeholder.
  Widget _chatHeader() {
    final (name, cwd) = context.select<PiViewModel, (String, String)>(
        (vm) => (vm.sessionName?.trim() ?? '', vm.workingDirectory ?? ''));

    return PaneHeader(
      title:
          name.isNotEmpty ? name : (cwd.isEmpty ? 'Pi Agent' : baseName(cwd)),
      titleTooltip: [
        if (name.isNotEmpty) name,
        cwd.isEmpty ? 'No directory selected' : cwd,
      ].join('\n'),
      subtitle: const Row(
        children: [
          _ConnectionDot(),
          SizedBox(width: 6),
          Flexible(child: ModelSelector()),
        ],
      ),
      actions: [
        // How full this conversation is, from Pi's own measurement: the figure
        // you act on, by starting a new session.
        const ContextMeter(),
        if (!_wide)
          IconButton(
            icon: const Icon(Icons.tune),
            tooltip: 'Settings',
            onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
          ),
      ],
    );
  }
}

/// The connection state as a dot and nothing else. It is not a control: it is the
/// one thing on this screen that has to be visible without asking for it.
class _ConnectionDot extends StatelessWidget {
  const _ConnectionDot();

  @override
  Widget build(BuildContext context) {
    final connected = context.select<PiViewModel, bool>((vm) => vm.isConnected);
    return Tooltip(
      message: connected ? 'Connected' : 'Disconnected',
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: connected ? Colors.green : Colors.red,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// What went wrong last, until it is dismissed.
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner();

  @override
  Widget build(BuildContext context) {
    final error = context.select<PiViewModel, String?>((vm) => vm.error);
    if (error == null) return const SizedBox.shrink();
    // errorContainer / onErrorContainer is the pair Material generates to be
    // legible on each other in every scheme.
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Material(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.only(left: 14),
          child: Row(
            children: [
              Expanded(
                child: Text(error,
                    style: TextStyle(color: scheme.onErrorContainer)),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                color: scheme.onErrorContainer,
                tooltip: 'Dismiss',
                onPressed: context.read<PiViewModel>().clearError,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The busy state for loading a saved conversation back into the live session.
///
/// A panel over the chat rather than a spinner in a corner: restoring a session
/// reads every saved `.jsonl` in the archive and then hands the history back,
/// which is seconds of doing nothing visible on a phone. The chat behind it is
/// the thing that is about to change, so that is what carries the notice.
class _ResumeOverlay extends StatelessWidget {
  const _ResumeOverlay();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Positioned.fill(
      child: ColoredBox(
        color: theme.colorScheme.surface.withValues(alpha: 0.72),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 12),
              Text('Restoring session…', style: theme.textTheme.bodyMedium),
            ],
          ),
        ),
      ),
    );
  }
}
