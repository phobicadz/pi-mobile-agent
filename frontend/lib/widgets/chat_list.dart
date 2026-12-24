import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ScrollCacheExtent, SliverMultiBoxAdaptorParentData;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:provider/provider.dart';
import '../models/pi_models.dart';
import '../providers/pi_view_model.dart';
import '../utils/responsive.dart';
import '../utils/session_edits.dart';
import 'chat_bubble.dart';
import 'turn_status.dart';

/// The chat scroll view, kept separate from the rest of the screen.
///
/// It rebuilds only when the message list actually changes
/// ([PiViewModel.messagesVersion]) instead of on every view-model notification,
/// and it follows the conversation while Pi is streaming without fighting the
/// user's own scroll gestures.
class ChatList extends StatefulWidget {
  /// Multiplier for the chat text, decided by [HomeScreen]'s text-size buttons
  /// and passed to every bubble. Defaulted so a list built on its own - in a
  /// test, or from a screen that has no buttons - renders at the size the
  /// bubbles were designed for.
  final double fontScale;

  /// Whether a tool call is one line that opens on tap, or drawn in full.
  ///
  /// Handed down from [HomeScreen]'s menu switch rather than read from the
  /// appearance provider inside a bubble, for the same reason the text size is:
  /// a rendered bubble body is cached, so whatever the rendering depends on has
  /// to be something the bubble was built with.
  final bool compact;

  /// Opens the list of edited files from the end of a reply that changed some.
  /// Null where that list is already on screen beside the chat.
  final VoidCallback? onReviewEdits;

  const ChatList({
    super.key,
    this.fontScale = 1.0,
    this.compact = false,
    this.onReviewEdits,
  });

  @override
  State<ChatList> createState() => ChatListState();
}

class ChatListState extends State<ChatList> {
  /// Distance from the bottom that still counts as "following the chat".
  static const double _stickTolerance = 120;

  /// How far beyond the screen rows are built, in screens, while nothing else is
  /// being prepared.
  static const double _nearby = 2;

  /// How far above the screen rows are being prepared, in pixels. See [_prepare].
  double _ahead = 0;
  Timer? _preparing;
  bool _unprepared = false;
  bool _running = false;
  double? _screenWidth;

  /// Rows out of sight that something has changed for since they were drawn.
  final Set<_KeptRowState> _behind = {};

  final ScrollController _scrollController = ScrollController();
  bool _followLatest = true;
  bool _scrollScheduled = false;
  int _lastVersion = -1;
  bool _lastThinking = false;
  int _stickAttempts = 0;
  double? _viewportHeight;

  /// Which messages the user has widened to the full column.
  ///
  /// This lives with the list, not with the bubble. Bubbles are rebuilt from a
  /// cached body on every scroll and are keyed by nothing, so state held in one
  /// would follow its position in the list - widen a reply, resume a session,
  /// and the width would land on whichever message happened to share the slot.
  final Set<String> _expandedIds = {};

  void _toggleExpanded(String key) {
    setState(() {
      if (!_expandedIds.remove(key)) _expandedIds.add(key);
    });
  }

  /// What a widened state is keyed on for a given message.
  ///
  /// Pi gives every message an id. A history entry that arrives without one
  /// falls back to its position: the list only ever grows at the end, so a
  /// position is as stable as that message can be. Keying on the empty id
  /// instead would widen every id-less message together, and refusing to key at
  /// all would make double-clicking them do nothing.
  String _widenedKey(int index, PiMessage message) =>
      message.id.isNotEmpty ? message.id : '#$index';

  /// Bubbles have no fixed height, so maxScrollExtent is only an estimate for
  /// the part of the list that has not been laid out yet. A single jump can
  /// land short; following it for a few frames lands on the real bottom.
  static const int _maxFollowUpFrames = 8;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    PaintingBinding.instance.systemFonts.addListener(_prepareAgain);
  }

  /// Lay out the rows nobody has scrolled to yet, while the chat is not doing
  /// anything.
  ///
  /// A conversation opens at its end, and what is above is laid out when it is
  /// scrolled to - which is the one moment a phone has no time for it. A reply
  /// with a table in it is several frames' worth of work and cannot be divided,
  /// but nobody sees a frame dropped by a chat that is standing still.
  ///
  /// Reaching further up is what does it, and [_KeptRow] is why it is still done
  /// once the reach is drawn back in.
  void _prepare() {
    _preparing?.cancel();
    if (!mounted) return;
    _preparing = Timer(const Duration(milliseconds: 30), () {
      final position = _scrollController.position;
      // A run draws frames of its own, and every row in reach is looked at in each
      // of them. What is laid out by now stays laid out; the rest can wait.
      if (_running) return _reach(0);
      if (position.isScrollingNotifier.value) return _prepare();

      if (_behind.isNotEmpty) {
        for (final row in _behind.take(2).toList()) {
          row.catchUp();
        }
        _prepare();
      } else if (_unprepared && _ahead < position.extentBefore) {
        _reach(math.max(_ahead, position.viewportDimension * _nearby) +
            position.viewportDimension);
        _prepare();
      } else {
        _unprepared = false;
        _reach(0);
      }
    });
  }

  /// What was laid out above is not what would be laid out now.
  ///
  /// Rows out of sight are told, and then wait to be scrolled to before doing
  /// anything about it. A font is the usual reason: the first emoji in a
  /// conversation sends for one, and every text in it is laid out again when it
  /// arrives - after the rows were prepared, and in time for the first scroll.
  void _prepareAgain() {
    _unprepared = true;
    _prepare();
  }

  void _fellBehind(_KeptRowState row) {
    _behind.add(row);
    _prepareAgain();
  }

  void _reach(double pixels) {
    if (mounted && pixels != _ahead) setState(() => _ahead = pixels);
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_prepareAgain);
    _preparing?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    // Rows are fetched two screens before they are seen, which is time enough.
    for (final row in _behind.where((row) => !row.shelved).toList()) {
      row.catchUp();
    }
    final position = _scrollController.position;
    final following =
        position.maxScrollExtent - position.pixels <= _stickTolerance;
    if (following == _followLatest || !mounted) return;

    // Scroll notifications can arrive while the framework is still running
    // build/layout callbacks; deferring keeps setState() out of that phase.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _followLatest = following);
      });
    } else {
      setState(() => _followLatest = following);
    }
  }

  /// Move to the newest message.
  ///
  /// Streaming appends content on every update, so an animated scroll would be
  /// restarted over and over — that stutter is most of what "janky chat" feels
  /// like. A jump tracks the text exactly, and it repeats for a few frames
  /// because the bottom of a variable-height list is only known once the
  /// bubbles below it have been laid out.
  void stickToBottom() {
    if (!mounted) return;
    if (!_followLatest) setState(() => _followLatest = true);
    _stickAttempts = 0;
    _stickNow();
  }

  /// Stay at the newest message when the chat's width changes under it.
  ///
  /// Text in a narrower column wraps into more lines, and the list keeps its
  /// offset from the top: without this the end of the conversation slides out of
  /// view while the bar is being dragged. Someone reading further up stays put.
  void followResize() {
    _prepareAgain();
    if (!_followLatest) return;
    _stickAttempts = 0;
    _scheduleStick();
  }

  /// And when its height does: the keyboard opening over a phone takes half of it,
  /// and the half it would hide is the message being answered.
  ///
  /// Only the viewport. A step opened near the end makes the conversation longer
  /// too, and jumping past what was just opened is not following anything.
  bool _onMetrics(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final height = notification.metrics.viewportDimension;
    final resized = _viewportHeight != null && _viewportHeight != height;
    _viewportHeight = height;
    if (resized) followResize();
    return false;
  }

  /// Scroll one viewport up or down: the PageUp / PageDown keys on a desktop
  /// keyboard.
  ///
  /// Returns whether anything moved. At the very top or bottom there is nothing
  /// to do, and the caller should not claim the key for nothing.
  ///
  /// A page is 90% of the viewport, not 100%: keeping a sliver of the previous
  /// screen is what makes paging readable instead of jumping somewhere
  /// unrecognisable. Landing back at the bottom resumes following the live chat.
  bool scrollByPage({required bool forward}) {
    if (!mounted || !_scrollController.hasClients) return false;

    final position = _scrollController.position;
    final page = position.viewportDimension * 0.9;
    final target = (position.pixels + (forward ? page : -page))
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 1) return false;

    // Jump, not animate: paging is a repeated key, and an animation would be
    // interrupted by the next press and look like sliding mush.
    position.jumpTo(target);

    final following =
        position.maxScrollExtent - position.pixels <= _stickTolerance;
    if (following != _followLatest) setState(() => _followLatest = following);
    if (following) _stickAttempts = 0;
    return true;
  }

  void _stickNow() {
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    // Already at the bottom: nothing to follow, and the next message re-triggers
    // this through the version bump anyway.
    if (position.pixels >= position.maxScrollExtent) return;
    position.jumpTo(position.maxScrollExtent);
    if (!_followLatest || _stickAttempts >= _maxFollowUpFrames) return;
    _stickAttempts++;
    WidgetsBinding.instance.addPostFrameCallback((_) => _stickNow());
  }

  void _scheduleStick() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted && _followLatest) stickToBottom();
    });
  }

  /// The rows as they were last built, and what each was built from.
  ///
  /// Handing the list the same widget again is what tells it nothing changed.
  /// Rows are kept once built, so without this every token of a reply would
  /// rebuild the whole conversation above it.
  final Map<PiMessage, (Object, Widget)> _items = Map.identity();

  Widget _itemOf(_Entry entry,
      {required bool busy, required double screenWidth}) {
    final message = entry.message;
    final expanded = _expandedIds.contains(entry.widenedKey);
    // The run Pi is still in has more to say, so what it changed is not reported
    // until it is over.
    final finished =
        entry.run != null && entry.endsRun && !message.streaming && !busy;
    final maxWidth =
        ResponsiveSizes.getChatMaxWidth(screenWidth, expanded: expanded);
    final review = finished && widget.onReviewEdits != null;

    // Everything a row is drawn from. A message is written to while it streams
    // and when a tool it called comes back, so the parts of it that change are
    // here too; colours are not, because a bubble asks the theme for those itself.
    final from = (
      (message.content, message.streaming, message.errorMessage),
      message.toolCalls.length,
      message.toolCalls.where((tool) => tool.result != null).length,
      (entry.startsRun, entry.endsRun, entry.ruleAbove, finished, review),
      (widget.fontScale, widget.compact, maxWidth, expanded),
    );
    if (_items[message] case (final was, final item) when was == from) {
      return item;
    }

    final joinsNext = !entry.endsRun;
    final item = AutomaticKeepAlive(
      key: ObjectKey(message),
      child: _KeptRow(
        // A picture is held decoded for as long as its row is, at its full size,
        // and a phone closes a page that holds enough of those.
        onBehind: _fellBehind,
        onGone: _behind.remove,
        keep: message.images.isEmpty &&
            message.toolCalls.every((tool) => tool.images.isEmpty),
        child: Padding(
          padding: EdgeInsets.only(bottom: joinsNext ? 0 : 12),
          // A centred column. The two sides of the conversation stay near each
          // other on a wide window instead of being pushed to opposite edges of it.
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: ChatBubble(
                message: message,
                fontScale: widget.fontScale,
                compact: widget.compact,
                expanded: expanded,
                onToggleExpanded: () => _toggleExpanded(entry.widenedKey),
                // The reply Pi is still writing carries the live status; finished
                // ones carry nothing.
                status: message.streaming
                    ? TurnStatusRow(compact: widget.compact)
                    : null,
                joinsPrevious: !entry.startsRun,
                joinsNext: joinsNext,
                ruleAbove: widget.compact && entry.ruleAbove,
                copyText: finished ? _copyTextOf(entry.run!) : null,
                footer: review ? _reviewButton(entry.run!) : null,
              ),
            ),
          ),
        ),
      ),
    );
    _items[message] = (from, item);
    return item;
  }

  /// Whether the run needs a segment of its own to say it is still going.
  ///
  /// A reply being written carries the live status itself. Waiting for the model
  /// is not one, and neither is a tool running: Pi has finished the message that
  /// called it, and without this a two-minute build would look like a chat that
  /// had stopped - under a line saying what it "ran".
  static bool _busyBetweenMessages(PiViewModel viewModel) {
    if (viewModel.awaitingModel) return true;
    final messages = viewModel.messages;
    return viewModel.isLoading &&
        !viewModel.resumingSession &&
        (messages.isEmpty || !messages.last.streaming);
  }

  final PiMessage _thinking = PiMessage(
    id: 'thinking',
    role: 'assistant',
    content: '',
    timestamp: DateTime.now(),
    streaming: true,
  );

  /// The messages that draw something, each knowing which reply it is part of.
  ///
  /// A *run* is Pi's consecutive messages: one per step, and one answer to the
  /// person reading it. A compaction and a line the app wrote itself both break
  /// one, because neither is Pi talking.
  List<_Entry> _entriesOf(List<PiMessage> messages, {required bool thinking}) {
    final entries = <_Entry>[];
    for (var i = 0; i < messages.length + (thinking ? 1 : 0); i++) {
      // The thinking indicator is not a stored message: it is exactly the
      // segment an empty streaming reply renders, so it matches Pi's own
      // replies instead of inventing its own design.
      final message = i < messages.length ? messages[i] : _thinking;
      if (!ChatBubble.isVisible(message)) continue;

      final inRun = message.role == 'assistant' &&
          message.compaction == null &&
          !message.localNote;
      final previous = entries.isEmpty ? null : entries.last;
      final joins = inRun && previous?.run != null;
      if (joins) previous!.endsRun = false;

      entries.add(_Entry(
        message: message,
        run: inRun
            ? ((joins ? previous!.run! : <PiMessage>[])..add(message))
            : null,
        startsRun: !joins,
        // Widening is a choice about a reply, so every segment of one shares it.
        widenedKey: joins ? previous!.widenedKey : _widenedKey(i, message),
        ruleAbove: joins &&
            previous!.message.toolCalls.isNotEmpty ==
                message.content.isNotEmpty,
      ));
    }
    return entries;
  }

  /// What copying a reply copies: what Pi said across the whole of it, or - for
  /// a run that said nothing - the calls it made.
  static String _copyTextOf(List<PiMessage> run) {
    final said = [
      for (final message in run)
        if (message.content.isNotEmpty) message.content,
    ];
    if (said.isNotEmpty) return said.join('\n\n');
    return run
        .map((message) => message.copyableText)
        .where((text) => text.isNotEmpty)
        .join('\n\n');
  }

  Widget? _reviewButton(List<PiMessage> run) {
    final count = editsOf(
      run.expand((message) => message.toolCalls),
      cwd: context.read<PiViewModel>().workingDirectory,
    ).length;
    return count == 0
        ? null
        : _ReviewButton(
            count: count,
            onPressed: () => widget.onReviewEdits?.call(),
          );
  }

  @override
  Widget build(BuildContext context) {
    return Selector<PiViewModel, (int, bool, bool)>(
      selector: (_, viewModel) => (
        viewModel.messagesVersion,
        _busyBetweenMessages(viewModel),
        viewModel.isLoading
      ),
      builder: (context, state, _) {
        final (version, thinking, running) = state;
        // Runs only when the message list changes or the thinking indicator
        // flips; the bubbles themselves are cached by ChatBubble, so unchanged
        // ones are not re-rendered.
        if (version != _lastVersion || thinking != _lastThinking) {
          _lastVersion = version;
          _lastThinking = thinking;
          _scheduleStick();
        }

        final entries = _entriesOf(
          context.read<PiViewModel>().messages,
          thinking: thinking,
        );
        final screenWidth = MediaQuery.sizeOf(context).width;

        // Where each message is now. The oldest are dropped as new ones arrive,
        // which moves every other one up: found by what it is, a row follows its
        // message instead of being rebuilt as its neighbour.
        final places = Map<Object?, int>.identity();
        for (final (index, entry) in entries.indexed) {
          places[entry.message] = index;
        }
        _items.removeWhere((message, _) => !places.containsKey(message));
        final ended = _running && !running;
        _running = running;
        if (ended && _unprepared) _prepare();
        if (entries.any((entry) => !_items.containsKey(entry.message)) ||
            screenWidth != _screenWidth) {
          _screenWidth = screenWidth;
          _prepareAgain();
        }

        return Stack(
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: _onMetrics,
              child: ListView.builder(
                controller: _scrollController,
                scrollCacheExtent: _ahead > 0
                    ? ScrollCacheExtent.pixels(_ahead)
                    : const ScrollCacheExtent.viewport(_nearby),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                itemCount: entries.length,
                // What these would wrap each row in is new every time, which hides
                // from the list that the row inside is not. A bubble has its own
                // repaint boundary, and [_itemOf] its own keep-alive.
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: false,
                addSemanticIndexes: false,
                findChildIndexCallback: (key) =>
                    places[(key as ObjectKey).value],
                itemBuilder: (context, index) => _itemOf(entries[index],
                    busy: running && index == entries.length - 1,
                    screenWidth: screenWidth),
              ),
            ),
            if (!_followLatest)
              Positioned(
                right: 16,
                bottom: 16,
                child: FloatingActionButton(
                  mini: true,
                  tooltip: 'Jump to the newest message',
                  onPressed: stickToBottom,
                  child: const Icon(Icons.keyboard_arrow_down),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// A message as the list draws it.
class _Entry {
  _Entry({
    required this.message,
    required this.run,
    required this.startsRun,
    required this.widenedKey,
    required this.ruleAbove,
  });

  final PiMessage message;

  /// Every message of the reply this one is part of, shared between them. Null
  /// for anything that is not Pi talking.
  final List<PiMessage>? run;

  final bool startsRun;
  bool endsRun = true;
  final String widenedKey;

  /// Whether the run turns here, from steps to text or from text to steps.
  final bool ruleAbove;
}

/// A row that is not thrown away when it is scrolled out of sight.
///
/// Laying out a reply is what makes a phone drop frames, a table in it more than
/// anything: every cell is a text of its own to shape. A list throws that away for
/// whatever leaves the screen, and does it all again when it is scrolled back to.
///
/// Out of sight it costs nothing but its memory - it is neither laid out nor
/// painted, a change of width included - and there are at most a hundred.
///
/// Nor is it redrawn. A theme fades into another over a dozen frames, and a
/// hundred rows keeping up with that is seconds of a frozen phone for something
/// nobody is looking at. A row on the shelf goes on being what it was, says that
/// it is behind, and is told when to catch up.
class _KeptRow extends StatefulWidget {
  const _KeptRow({
    required this.keep,
    required this.onBehind,
    required this.onGone,
    required this.child,
  });

  final bool keep;
  final void Function(_KeptRowState row) onBehind;
  final void Function(_KeptRowState row) onGone;
  final Widget child;

  @override
  State<_KeptRow> createState() => _KeptRowState();
}

class _KeptRowState extends State<_KeptRow>
    with AutomaticKeepAliveClientMixin<_KeptRow> {
  Widget? _drawn;
  bool _catchingUp = false;

  @override
  bool get wantKeepAlive => widget.keep;

  /// Whether the list is holding this row without showing it.
  bool get shelved {
    final data = context.findRenderObject()?.parentData;
    return data is SliverMultiBoxAdaptorParentData && data.keptAlive;
  }

  void catchUp() {
    widget.onGone(this);
    setState(() => _catchingUp = true);
  }

  @override
  void didUpdateWidget(_KeptRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keep != widget.keep) updateKeepAlive();
  }

  @override
  void dispose() {
    widget.onGone(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Asked for here, on behalf of everything inside: what is wrapped around the
    // row below is what the row sees, so nothing in it hears of a change that this
    // has not passed on.
    Theme.of(context);
    DefaultTextStyle.of(context);

    final drawn = _drawn;
    if (drawn != null && !_catchingUp && shelved) {
      widget.onBehind(this);
      return drawn;
    }
    _catchingUp = false;
    return _drawn =
        InheritedTheme.capture(from: context, to: null).wrap(widget.child);
  }
}

/// Opens the edits of the reply it is under.
class _ReviewButton extends StatelessWidget {
  const _ReviewButton({required this.count, required this.onPressed});

  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: const Icon(Icons.difference_outlined, size: 18),
      label: Text('Review $count edited ${count == 1 ? 'file' : 'files'}'),
    );
  }
}
