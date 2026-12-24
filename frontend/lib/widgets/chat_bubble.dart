import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../models/pi_models.dart';
import '../utils/chat_palette.dart';
import '../utils/clipboard.dart';
import '../utils/code_highlight.dart';
import '../utils/format.dart';
import '../utils/markdown_tables.dart';
import '../utils/responsive.dart';
import '../utils/session_edits.dart';
import '../utils/toast.dart';
import '../utils/tool_step.dart';
import 'diff_block.dart';
import 'image_viewer.dart';
import 'turn_status.dart';

class ChatBubble extends StatelessWidget {
  final PiMessage message;

  /// Live busy indicator for a reply that is still streaming. Only
  /// [ChatList] decides which bubble gets one, so a finished bubble never
  /// subscribes to the stream at all.
  final Widget? status;

  /// Whether this bubble takes the whole width of the chat instead of the usual
  /// column. Held by [ChatList], not by the bubble: bubbles are rebuilt from a
  /// cached body on every scroll and carry no key of their own, so state kept
  /// here would follow a position in the list rather than the message.
  final bool expanded;

  /// Double-click / double-tap the bubble. Null leaves it at its normal width.
  final VoidCallback? onToggleExpanded;

  /// Multiplier for every size in this bubble, from the app bar's text-size
  /// buttons. 1.0 is the size the bubbles were laid out for.
  ///
  /// Passed in rather than read from a provider here because the rendered body is
  /// cached: whatever the rendering depends on has to be part of the cache key, a
  /// size a bubble reads for itself would not be.
  final double fontScale;

  /// Steps as lines: a tool call is what it did and to what, and opens on tap.
  ///
  /// Passed in like [fontScale], for the same reason - the body is cached, so a
  /// view mode a bubble read for itself would not be part of the cache key, and
  /// toggling the setting would leave every message in the shape it had before.
  final bool compact;

  /// Whether this message continues the bubble above it, and whether the next
  /// one continues this one.
  ///
  /// Pi sends a message per step, so one answer is many of them. They are drawn
  /// as one bubble, but stay one list item each: merging them would build a
  /// hundred-step run whole every time any of it scrolled into view, and would
  /// throw away the body cache whenever the last step changed.
  final bool joinsPrevious;
  final bool joinsNext;

  /// A line above this segment, where the run turns from work to text or back.
  final bool ruleAbove;

  /// What the copy button copies, when that is more than this message: the last
  /// segment of a run copies the whole answer.
  final String? copyText;

  /// A control under the reply, beside the copy button.
  final Widget? footer;

  const ChatBubble({
    super.key,
    required this.message,
    this.status,
    this.expanded = false,
    this.onToggleExpanded,
    this.fontScale = 1.0,
    this.compact = false,
    this.joinsPrevious = false,
    this.joinsNext = false,
    this.ruleAbove = false,
    this.copyText,
    this.footer,
  });

  /// One size in this bubble, scaled.
  ///
  /// The sizes stay written as the values the chat was designed at, so the
  /// design is still readable in the code and only one thing multiplies them.
  double _font(double base) => base * fontScale;

  /// Whether a message draws anything.
  ///
  /// An assistant reply that has started but has no text yet is Pi thinking.
  /// Keeping it renders the bubble plus its live status, which is the typing
  /// indicator; empty finished messages stay hidden - unless the provider
  /// reported why it failed, which is the whole content of that reply. A
  /// compaction always draws: "the pause freed nothing" is worth saying.
  static bool isVisible(PiMessage message) =>
      message.compaction != null ||
      message.content.isNotEmpty ||
      message.toolCalls.isNotEmpty ||
      message.images.isNotEmpty ||
      message.errorMessage != null ||
      message.streaming;

  @override
  Widget build(BuildContext context) {
    final isAssistant = message.role == 'assistant';

    if (!isVisible(message)) return const SizedBox.shrink();

    // Every colour in this bubble comes from the theme the app is on, including
    // whichever colour scheme was chosen in the settings. See
    // utils/chat_palette.dart for what each one is, and why they are token pairs
    // rather than the literals these replace.
    final palette = ChatPalette.from(Theme.of(context));
    final bubbleColor = palette.bubbleFor(isAssistant);
    final mutedColor = palette.muted;

    // Pi summarised the conversation here. It is drawn outside the bubble
    // because it is not a turn of the conversation: Pi replaced part of the
    // transcript, and the line that says so belongs to neither side. It goes
    // through the same body cache as a reply - a real summary is a hundred-plus
    // lines of markdown, and re-parsing it on every token of the next reply is
    // exactly the cost that cache exists to avoid.
    if (message.compaction != null) {
      return _buildCompactionCard(context, message.compaction!, palette);
    }

    // A line the app wrote rather than a reply from Pi: no bubble, no accent,
    // no copy button. Without it the chat shows nothing at all for a run that
    // ended without answering, and silence reads the same as a reply that was
    // never attempted.
    if (message.localNote) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.not_interested,
                size: 15, color: mutedColor, semanticLabel: 'no reply'),
            const SizedBox(width: 8),
            Expanded(
              child: SelectableText(
                message.content,
                style: TextStyle(
                  color: mutedColor,
                  fontSize: _font(12.5),
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Colour coding by output kind, in whichever hues the scheme currently puts
    // there: your own messages take the scheme's primary family, Pi's replies
    // its tertiary. Two distinct hues whatever the seed is - that split is the
    // design, the particular teal and blue it used to be was not.
    // A tool call is part of Pi's turn, so it stays in the accent of the reply
    // it appears in and is set apart by shape - a bordered, raised card - rather
    // than by a second hue. Results keep green: it is the one signal that says
    // "this is output", and a signal that moved with the user's colour choice
    // would stop being one.
    final accentColor = palette.accentFor(isAssistant);
    // The colours a message's *parts* are drawn in are read where the parts are
    // built (`_buildBody`), from the same palette: what is left here is what the
    // bubble's own chrome needs - its background, its accent, its muted icons.

    // Rendering a bubble means parsing Markdown and highlighting every code
    // block, which is far too expensive to repeat while scrolling. The rendered
    // children are cached per message content, so re-entering the viewport
    // hands back the *same widget instances* and Flutter skips rebuilding those
    // subtrees entirely. Only a message that is still streaming changes.
    final cacheKey = _signatureOf(message, palette, fontScale, compact);
    final body = _BubbleBodyCache.lookup(cacheKey) ??
        _buildBody(context, message, palette, isAssistant);
    _BubbleBodyCache.store(cacheKey, body);

    // MediaQuery.sizeOf only depends on the window size, not on the soft
    // keyboard, so bubbles do not re-render every time the input field gains
    // focus on a phone.
    //
    // Use responsive sizing based on screen size for optimal readability:
    // - Phone: full width (already constrained by list padding)
    // - Tablet: narrower measure for better readability
    // - Desktop: even narrower for optimal line length
    //
    // Widening changes the limit, not the content: the Markdown body comes back
    // out of the cache as the same widget instances and re-lays out in the
    // wider box.
    final screenWidth = MediaQuery.sizeOf(context).width;
    // On a phone there is nothing wider to go to: the reply already takes the
    // column, so the double-tap would be a gesture that does nothing.
    final phone = ResponsiveSizes.isPhone(screenWidth);
    final maxWidth =
        ResponsiveSizes.getChatMaxWidth(screenWidth, expanded: expanded);

    // Nothing to copy, no button - and none on a segment that is not the end of
    // its bubble, or on a reply still being written.
    final copyable = copyText ?? message.copyableText;
    final copyButton = copyable.isEmpty || joinsNext || status != null
        ? null
        : IconButton(
            icon: const Icon(Icons.content_copy, size: 15),
            // Measured on the bubble it is drawn on: `onPrimaryContainer` is
            // the colour M3 publishes for your own.
            color: isAssistant ? mutedColor : palette.userHeader,
            tooltip: 'Copy',
            visualDensity: VisualDensity.compact,
            style: IconButton.styleFrom(
              minimumSize: const Size(32, 32),
              padding: const EdgeInsets.all(4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _copyMessage(context, copyable),
          );

    // One selection area for the whole reply, not a selectable widget per
    // Markdown block.
    //
    // `MarkdownBody(selectable: true)` builds a `SelectableText` - a read-only
    // text field with its own focus and its own selection - for every paragraph,
    // list and heading. Each one is its own selection domain, so a chunk that
    // starts in one paragraph and ends in another, or runs across a code block,
    // has no drag that reaches it. With the blocks rendered as plain `Text.rich`
    // inside a single SelectionArea they share one selection registry.
    final content = SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: body,
      ),
    );

    // The corner that points at whoever said it is the tight one; where a
    // segment meets the next there is no corner at all.
    const round = Radius.circular(18), tail = Radius.circular(4);
    final radius = BorderRadius.only(
      topLeft: joinsPrevious ? Radius.zero : round,
      topRight: joinsPrevious ? Radius.zero : round,
      bottomLeft: joinsNext ? Radius.zero : (isAssistant ? tail : round),
      bottomRight: joinsNext ? Radius.zero : (isAssistant ? round : tail),
    );

    final bubble = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTap: phone ? null : onToggleExpanded,
      // A slow glow around the reply Pi is still writing. The status line inside
      // the bubble names what is happening; this is the part a wall of finished
      // messages cannot show - which bubble is the live one.
      child: _ProcessingGlow(
        active: message.streaming,
        color: accentColor,
        borderRadius: radius,
        joinsPrevious: joinsPrevious,
        child: Container(
          width: isAssistant ? double.infinity : null,
          constraints: BoxConstraints(maxWidth: maxWidth),
          padding: EdgeInsets.fromLTRB(
              14, joinsPrevious ? 0 : 10, 14, joinsNext ? 0 : 10),
          decoration: BoxDecoration(
            color: bubbleColor,
            borderRadius: radius,
            // Two boxes of one colour meeting at a fractional pixel show a
            // hairline of the page between them. This paints the seam shut.
            boxShadow: [
              if (joinsPrevious)
                BoxShadow(color: bubbleColor, offset: const Offset(0, -1)),
            ],
          ),
          child: isAssistant
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (ruleAbove) _rule(palette),
                    content,
                    // The one busy indicator: passed in by ChatList for the
                    // bubble that is actually streaming, so there is never a
                    // second spinner anywhere else.
                    if (status != null) status!,
                    if (footer != null || copyButton != null)
                      Padding(
                        padding: EdgeInsets.only(top: footer == null ? 0 : 8),
                        child: Row(
                          children: [
                            if (footer != null)
                              Expanded(child: footer!)
                            else
                              const Spacer(),
                            if (copyButton != null) copyButton,
                          ],
                        ),
                      ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(child: content),
                    if (copyButton != null) ...[
                      const SizedBox(width: 6),
                      copyButton,
                    ],
                  ],
                ),
        ),
      ),
    );

    return RepaintBoundary(
      child: Align(
        alignment: isAssistant ? Alignment.centerLeft : Alignment.centerRight,
        // Side and colour say who is speaking. Neither reaches a screen reader,
        // so it is also said in words.
        child: Semantics(
          container: true,
          label: joinsPrevious ? null : (isAssistant ? 'Pi' : 'You'),
          child: isAssistant
              ? bubble
              : Padding(padding: const EdgeInsets.only(left: 40), child: bubble),
        ),
      ),
    );
  }

  /// Copies the whole reply - Markdown source, code fences included, which is
  /// what you want when you copy from a chat - and says whether it worked.
  Future<void> _copyMessage(BuildContext context, String text) async {
    final outcome = await copyToClipboard(text);
    if (!context.mounted) return;
    showToast(
      context,
      outcome == CopyOutcome.copied
          ? 'Copied to clipboard'
          : 'Copy failed - this browser blocked it',
      isError: outcome != CopyOutcome.copied,
    );
  }

  /// The line Pi drew through the transcript when it summarised it.
  ///
  /// Full width, its own surface, no tail: a bubble is the shape of "someone in
  /// this conversation said something", and this is not that. It is a page break
  /// with a measurement on it, so it is drawn as one - a card on the same scale
  /// as a tool card, at the width the chat is already read at.
  ///
  /// The card is cached the way a reply body is. The width is applied outside the
  /// cache, so widening the column re-lays out the cached widgets instead of
  /// rebuilding them.
  Widget _buildCompactionCard(BuildContext context, PiCompaction compaction,
      ChatPalette palette) {
    final cacheKey = Object.hash(
      'compaction',
      compaction.reason,
      compaction.tokensBefore,
      compaction.tokensAfter,
      compaction.aborted,
      compaction.errorMessage,
      compaction.summary,
      palette.cacheKey,
      fontScale,
      compact,
    );
    final body = _BubbleBodyCache.lookup(cacheKey) ??
        _buildCompactionBody(context, compaction, palette);
    _BubbleBodyCache.store(cacheKey, body);

    final maxWidth = ResponsiveSizes.getChatMaxWidth(
        MediaQuery.sizeOf(context).width,
        expanded: expanded);

    return RepaintBoundary(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.toolCard,
            borderRadius: BorderRadius.circular(12),
            // A hairline rather than a step of elevation: this card is not a
            // card *inside* a reply, it is the transcript's own, and the border
            // is what keeps it from reading as a bubble with nothing in it.
            // A hairline that is *visible* on this card — see `cardBorder`.
            border: Border.all(color: palette.cardBorder),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: body,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildCompactionBody(BuildContext context,
      PiCompaction compaction, ChatPalette palette) {
    final theme = Theme.of(context);
    final failed = compaction.failed;
    // The accent that already means "Pi did this", or the error colour when it
    // did not: a compaction is Pi's own action on its own memory, and the one
    // thing a reader needs off a glance is whether it worked.
    final signal = failed ? palette.error : palette.assistantAccent;
    final label = compactionLabel(compaction);
    final reason = compactionReason(compaction.reason);
    final tokens =
        compactionTokens(compaction.tokensBefore, compaction.tokensAfter);
    final chrome = theme.textTheme.labelSmall?.copyWith(
      color: palette.toolText,
      fontSize: _font(12),
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return [
      Row(
        children: [
          Icon(Icons.compress, size: 16, color: signal),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: signal,
                fontWeight: FontWeight.w600,
                fontSize: _font(12.5),
              ),
            ),
          ),
          if (tokens.isNotEmpty) Text(tokens, style: chrome),
          if (compaction.summary.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.copy, size: 15),
              tooltip: 'Copy summary',
              visualDensity: VisualDensity.compact,
              // Quiet, but quiet *on this card*.
              color: palette.toolText,
              // The summary is the one part of this a person might want
              // somewhere else - pasted into a new session, or a note.
              onPressed: () => _copyMessage(context, message.copyableText),
            ),
        ],
      ),
      if (reason.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(reason, style: chrome),
      ],
      if (failed) ...[
        const SizedBox(height: 4),
        Text(
          compaction.errorMessage ??
              'The summarisation call returned nothing.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: palette.toolError,
            fontSize: _font(12.5),
          ),
        ),
      ],
      // The compact view keeps the fact and drops the document. What that mode
      // exists to keep off a phone screen is exactly this: a hundred lines of
      // prose Pi wrote to itself.
      if (!compact && compaction.summary.isNotEmpty) ...[
        const SizedBox(height: 8),
        Divider(height: 1, thickness: 1, color: palette.cardBorder),
        const SizedBox(height: 6),
        _CompactionSummary(
          summary: compaction.summary,
          // A link inside this card is read on the card, not on a reply.
          linkColor: palette.linkOnCard,
          // The summary is the card's *content*, not chrome on it: it is drawn
          // in the card's body colour, and the label/reason/token lines keep
          // `toolText`. See `cardText`.
          render: (context, text) =>
              _buildContent(context, text, palette.cardText, palette),
        ),
      ],
    ];
  }

  List<Widget> _buildBody(BuildContext context, PiMessage message,
      ChatPalette palette, bool isAssistant) {
    // Read here rather than handed in from `build`: the role of this message is
    // what picks the colours, and everything below already knows the role.
    final bodyColor = palette.bodyFor(isAssistant);
    // Tool calls only ever appear in an assistant reply, so the card uses that
    // reply's own accent - the same hue that says "Pi" in the header - measured
    // on the card it is actually drawn on. A tool card is a different surface
    // from the bubble, and an accent at 3.8:1 has stopped meaning "Pi did this".
    final toolColor = palette.accentOnCard;
    return [
      // Sent first: an image is the thing the user actually asked about, and a
      // caption under it is the comment on it.
      if (message.images.isNotEmpty)
        _buildImages(message, palette),
      if (message.errorMessage != null)
        _buildModelError(context, message, palette),
      if (message.content.isNotEmpty)
        _buildContent(context, message.content, bodyColor, palette),
      // The answer and the work are told apart by a line, not by a box each.
      if (compact && message.content.isNotEmpty && message.toolCalls.isNotEmpty)
        _rule(palette),
      for (final tool in message.toolCalls)
        _buildTool(tool, toolColor, palette),
    ];
  }

  /// A response the provider refused. Pi reports why in `errorMessage`, and that
  /// text is the only thing the run produced - hiding it is what makes a model
  /// the account cannot use look like a model that is simply not answering.
  Widget _rule(ChatPalette palette) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Divider(height: 1, thickness: 1, color: palette.bubbleRule),
      );

  Widget _buildModelError(
      BuildContext context, PiMessage message, ChatPalette palette) {
    final color = palette.error;
    final detail = message.errorMessage!.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message.stopReason == 'error' || message.stopReason == null
                  ? detail
                  : '$detail (${message.stopReason})',
              style: TextStyle(
                color: color,
                fontSize: _font(13),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The images the user sent with this message.
  ///
  /// Thumbnails in a wrap, each one opening full screen on tap. A phone photo of
  /// a whiteboard or an error on another screen is unreadable at 160px, and the
  /// only useful thing about a thumbnail is what it opens.
  Widget _buildImages(PiMessage message, ChatPalette palette) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final image in message.images)
            _ImageThumbnail(image: image, palette: palette, fontScale: fontScale),
        ],
      ),
    );
  }

  /// Hash of everything the cached rendering depends on. Content length is
  /// folded in alongside the hash so two different messages cannot silently
  /// share an entry.
  ///
  /// The text size is part of it for the same reason the theme is: changing the
  /// size changes what the rendered children say, so a cache entry keyed without
  /// it would hand back the old sizes for content that has not changed - which is
  /// every message in the chat at once.
  ///
  /// So is the whole palette, not just its brightness. A cached body is a
  /// finished subtree with literal colours already in it; keying it by brightness
  /// alone would do the same thing to a colour-scheme change - every message in
  /// the chat keeping the colours it was rendered with.
  static int _signatureOf(
      PiMessage message, ChatPalette palette, double fontScale, bool compact) {
    return Object.hash(
      message.role,
      palette.cacheKey,
      fontScale,
      compact,
      message.localNote,
      message.content.length,
      Object.hashAll(message.content.codeUnits),
      message.errorMessage,
      message.stopReason,
      message.images.length,
      Object.hashAll([
        for (final image in message.images)
          Object.hash(image.mimeType, image.name, image.base64Data.length),
      ]),
      message.toolCalls.length,
      Object.hashAll([
        for (final tool in message.toolCalls)
          Object.hash(
            tool.id,
            tool.name,
            tool.isError,
            tool.result?.length ?? -1,
            Object.hashAll(tool.result?.codeUnits ?? const <int>[]),
            // The images a tool returned are part of what it returned, and a
            // cached card that never saw them would keep not showing them.
            tool.images.length,
            Object.hashAll([
              for (final image in tool.images)
                Object.hash(image.mimeType, image.name, image.base64Data.length),
            ]),
            Object.hashAll([
              for (final entry in tool.arguments.entries)
                Object.hash(entry.key, '${entry.value}'),
            ]),
          ),
      ]),
    );
  }

  /// The padding a table's cells get.
  ///
  /// flutter_markdown's own default is 16 left and right, which on a phone is
  /// 32px of a 73px column spent on nothing - and whatever is left inside is
  /// what has to wrap. Measured on the same table: 10 and 6 makes it a third
  /// shorter and a third cheaper to scroll past.
  static const EdgeInsets _tableCellPadding =
      EdgeInsets.symmetric(horizontal: 10, vertical: 6);

  Widget _buildContent(BuildContext context, String text, Color textColor,
      ChatPalette palette) {
    try {
      // Check if it looks like markdown. A pipe is in that list because a table
      // with no other markup in it was being drawn as its source - a wall of
      // `|` characters - which is the same complaint as a slow table, only
      // uglier: the reply had the structure and the app refused to show it.
      if (text.contains('```') ||
          text.contains('#') ||
          text.contains('**') ||
          text.contains('|')) {
        // For very large content, truncate for markdown parsing to improve performance
        final renderText =
            text.length > 8000 ? '${text.substring(0, 8000)}…' : text;
        final segments = splitMarkdownTables(renderText);
        if (segments.length == 1 && !segments.first.isTable) {
          return _markdownBody(
              context, segments.first.source, textColor, palette);
        }

        // A reply is a document, and a document is laid out by what is left
        // over. A table is a grid, and a grid asked how wide its columns want
        // to be answers that question under the width it has been given - which
        // is why a table on a phone used to be six columns of 73px and a screen
        // and a half tall. Split out, a table gets asked the question properly:
        // measured from its own text, at the width its own text needs.
        //
        // A table that fits is rendered exactly as it was. A table that does
        // not scrolls sideways, which is what this app already does for a code
        // block, and what every other narrow reader does for a table.
        final bodyStyle = TextStyle(fontSize: _font(13), color: textColor);
        final codeStyle = TextStyle(
            fontSize: _font(13),
            fontFamily: 'JetBrainsMono',
            color: textColor);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final segment in segments)
              segment.isTable
                  ? MarkdownTableFrame(
                      // Once, here, inside the body that is already cached -
                      // which is the only reason measuring a whole table is not
                      // the cost this change exists to remove.
                      preferredWidth: tablePreferredWidth(
                        segment.source,
                        bodyStyle: bodyStyle,
                        codeStyle: codeStyle,
                        cellPadding: _tableCellPadding,
                      ),
                      tableBuilder: (context, width) => SizedBox(
                        width: width,
                        child: _markdownBody(
                            context, segment.source, textColor, palette),
                      ),
                    )
                  : _markdownBody(
                      context, segment.source, textColor, palette),
          ],
        );
      }
    } catch (e) {
      // Fallback to plain text
    }

    return Text(
      text,
      style: TextStyle(fontSize: _font(14), color: textColor, height: 1.4),
    );
  }

  /// One piece of the reply, rendered as Markdown.
  ///
  /// Splitting a reply into pieces is about the width each piece is laid out at
  /// and nothing else: the same builders, the same style sheet, so a table cut
  /// out of a document looks like the document it came from.
  Widget _markdownBody(BuildContext context, String data, Color textColor,
      ChatPalette palette) {
    final isDark = palette.isDark;
    return MarkdownBody(
      data: data,
      // False on purpose: this bubble is inside a SelectionArea. `true` here
      // would put a separate text field around every block and split the
      // reply back into pieces that cannot be selected across.
      selectable: false,
      // Fenced code blocks get full syntax highlighting.
      builders: {
        'pre': _HighlightCodeBuilder(
            isDark: isDark,
            fontSize: _font(13),
            background: palette.codeBackground,
            foreground: palette.codeForeground),
        // A link in a reply is read on that reply, which is a different surface
      // from the one `primary` was raised for.
      'a': _LinkBuilder(color: palette.linkOnBubble, fontSize: _font(14)),
      },
      styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
        p: TextStyle(fontSize: _font(14), color: textColor, height: 1.4),
        tableBody: TextStyle(fontSize: _font(13), color: textColor),
        tableCellsPadding: _tableCellPadding,
        code: TextStyle(
          fontSize: _font(13),
          fontFamily: 'JetBrainsMono',
          color: textColor,
          backgroundColor: palette.inlineCodeBackground,
        ),
        h1: TextStyle(
            fontSize: _font(20),
            fontWeight: FontWeight.bold,
            color: textColor),
        h2: TextStyle(
            fontSize: _font(18),
            fontWeight: FontWeight.bold,
            color: textColor),
        h3: TextStyle(
            fontSize: _font(16),
            fontWeight: FontWeight.bold,
            color: textColor),
        strong: TextStyle(
            fontSize: _font(14),
            fontWeight: FontWeight.bold,
            color: textColor),
        blockquote: TextStyle(fontSize: _font(14), color: textColor),
      ),
    );
  }

  Widget _buildTool(PiTool tool, Color toolColor, ChatPalette palette) {
    if (compact) {
      return _ToolStepLine(
        // Keyed by the call, so an opened step stays open while the reply it is
        // in keeps streaming and its body is rebuilt around it.
        key: tool.id.isEmpty ? null : ValueKey(tool.id),
        tool: tool,
        palette: palette,
        fontScale: fontScale,
        // An image is not one of the things the short view keeps off the screen.
        // What it folds away is the mechanics of a call - its arguments, its
        // diff, its output - and a picture the agent made is the thing the user
        // asked for.
        images: _toolImages(tool, palette),
        detail: () => _toolCard(palette, [
          ..._buildToolArgs(tool, palette),
          ..._toolOutput(tool, palette),
        ]),
      );
    }

    return _toolCard(palette, [
      Row(
        children: [
          Icon(Icons.build, size: 14, color: toolColor),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              tool.name,
              style: TextStyle(
                fontSize: _font(12),
                fontWeight: FontWeight.bold,
                color: toolColor,
              ),
            ),
          ),
        ],
      ),
      ..._buildToolArgs(tool, palette),
      // Before the text half of the result. A tool that returns an image
      // returns the thing that was asked for; the text beside it is the note
      // on it - for a `codemode` script, the wall of script output that ends
      // with the path the image was saved to.
      ..._toolImages(tool, palette),
      ..._toolOutput(tool, palette),
    ]);
  }

  Widget _toolCard(ChatPalette palette, List<Widget> children) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: palette.toolCard,
          border: Border.all(color: palette.cardBorder.withValues(alpha: 0.6)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );

  /// What a call printed, named the way the arguments above it are. Without a
  /// label the block under a command is just more text in the card, and "what it
  /// ran" and "what came back" read as one undifferentiated blob.
  List<Widget> _toolOutput(PiTool tool, ChatPalette palette) {
    if (tool.result == null || tool.result!.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 3),
        child: _toolLabel('output', palette),
      ),
      _buildToolResult(tool, palette),
    ];
  }

  /// The images a tool returned, drawn in the card that returned them.
  ///
  /// The same treatment as an image the user sent, for the same reason: a
  /// thumbnail whose only job is what it opens. A generated picture is not
  /// readable at any size a chat bubble has room for, and the app already has
  /// one rule for an image in the chat - a second one would be a second rule
  /// for the same thing, applied to whichever half of the transcript it came from.
  ///
  /// `PiImage` is what a tool result's image block already is, so there is no
  /// second kind of image to draw here: [_ImageThumbnail] and the full-screen
  /// viewer are the ones the user's own images go through.
  List<Widget> _toolImages(PiTool tool, ChatPalette palette) {
    if (tool.images.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final image in tool.images)
              _ImageThumbnail(
                  image: image, palette: palette, fontScale: fontScale),
          ],
        ),
      ),
    ];
  }

  /// A tool call's arguments, drawn as arguments.
  ///
  /// They used to be one `key: value, key: value` line in the same proportional
  /// text as the reply around it - which is why a command read as part of the
  /// prose. The arguments are the thing the agent actually ran, so each one gets
  /// its own line in monospace with the parameter name as a small label above
  /// it, and a shell command gets the syntax colouring every other code block in
  /// the app already gets: a command line is code, and it is the one part of a
  /// tool call that always was.
  ///
  /// Only a shell command is coloured. The rest are paths and line numbers, and
  /// guessing a language for `/home/adam/...` is guessing about a string that
  /// has no language.
  /// A small label naming a block inside a tool card - a parameter name, or the
  /// output the call produced. One style, because they are the same kind of
  /// thing: a saying about the block below it, not part of the block.
  ///
  /// Its default colour is the card's quiet text — `toolText`, the token that
  /// was introduced for exactly this text and these cards, and which four call
  /// sites were still drawing in the un-raised `muted` (3.07:1 under Dracula).
  /// A caller that means a *signal* — a diff half's green or red — passes it.
  Widget _toolLabel(String text, ChatPalette palette, {Color? color}) => Text(
        text,
        style: TextStyle(
          fontSize: _font(10.5),
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: color ?? palette.toolText,
        ),
      );

  List<Widget> _buildToolArgs(PiTool tool, ChatPalette palette) {
    final shell = isShellTool(tool.name);
    final language = _languageOfTool(tool);
    final blocks = <Widget>[];
    for (final entry in tool.arguments.entries) {
      // An `edit` carries its changes as a list of {oldText, newText} pairs.
      // Printed as one value that is `[{oldText: <four lines>, newText: <five
      // lines…}]`, which is how the edit itself used to read. Each pair gets
      // its own removed / added block instead.
      if (entry.key == 'edits' && _isEditList(entry.value)) {
        blocks.addAll(_diffBlocks(entry.value as List, language, palette));
        continue;
      }

      final value = '${entry.value ?? ''}';
      if (value.trim().isEmpty) continue;

      // Text going into a file is code, whatever the tool spelled it as. A path
      // or a line number is an argument, and stays one.
      final direction = _textArgs[entry.key];
      if (direction != null) {
        blocks
            .add(_textArgBlock(entry.key, value, direction, language, palette));
        continue;
      }
      blocks.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _toolLabel(entry.key, palette),
            const SizedBox(height: 3),
            if (shell)
              HighlightedCode(
                value,
                language: 'shell',
                isDark: palette.isDark,
                // Smaller than a fenced block in a reply: this is one line of
                // what the agent ran, inside a card, not a block someone wrote.
                // Its text colour is the theme's, so the parts of a command the
                // grammar leaves alone - a path, a subcommand - are as legible
                // as the parts it colours.
                textStyle: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: _font(12),
                  color: palette.codeForeground,
                ),
                // The card's own surfaces, inset one step, rather than a code
                // theme's grey: a fixed dark block inside a card the scheme
                // already painted is two palettes in the same box.
                background: palette.codeBackground,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              )
            else
              Text(
                value,
                style: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: _font(12),
                  // A path and a line number are not what the card is about -
                  // the diff or the command below is - but they are still text a
                  // person reads, and a medium grey on a dark card is under what
                  // text needs. `toolText` is that line drawn in the right one.
                  color: palette.toolText,
                ),
              ),
          ],
        ),
      ));
    }
    return blocks;
  }

  static bool _isEditList(Object? value) =>
      value is List && value.isNotEmpty && value.every((e) => e is Map);

  /// One block per half of every pair in an `edit`'s `edits` list.
  ///
  /// Removed before added, in each pair: that is the order a diff is read in,
  /// and the order the change happened in.
  List<Widget> _diffBlocks(List edits, String? language, ChatPalette palette) {
    final blocks = <Widget>[];
    for (final edit in edits) {
      final pair = edit as Map;
      for (final slot in _diffSlots) {
        final value = '${pair[slot.key] ?? ''}';
        if (value.trim().isEmpty) continue;
        blocks.add(
            _textArgBlock(slot.key, value, slot.direction, language, palette));
      }
    }
    return blocks;
  }

  /// A half of a diff: the text, drawn as the code it is, with which way it
  /// moved said twice - in the label, and on the edge of the block so it is
  /// still said while you are reading the text rather than above it.
  ///
  /// Long text is folded, and said to be folded: see `DiffBlock`.
  Widget _textArgBlock(String key, String value, _Diff direction,
      String? language, ChatPalette palette) {
    final signal =
        direction == _Diff.added ? palette.diffAdded : palette.diffRemoved;
    final surface =
        direction == _Diff.added ? palette.addedBlock : palette.removedBlock;

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _toolLabel('${direction.sign} $key', palette, color: signal),
          const SizedBox(height: 3),
          DiffBlock(
            source: value,
            language: language,
            palette: palette,
            signal: signal,
            background: surface,
            fontScale: fontScale,
          ),
        ],
      ),
    );
  }

  /// The language the *file* a tool call is about is written in.
  ///
  /// An edit's new text is Dart because the path is a `.dart`, not because the
  /// text looked like Dart. Guessing from content is how a shell command gets
  /// coloured by a Dart grammar. A document is `plaintext` on purpose: the file
  /// viewer's own rule, so an edit to a README is not coloured by a guess.
  String? _languageOfTool(PiTool tool) {
    for (final key in toolPathArgs) {
      final value = tool.arguments[key];
      if (value is String && value.isNotEmpty) {
        return isProsePath(value) ? 'plaintext' : languageForPath(value);
      }
    }
    return null;
  }

  /// What a compaction line is called.
  ///
  /// The wording is state-dependent on purpose, because the two states are what
  /// a reader is checking: "Context compacted" reports something that happened
  /// and freed room, "Compaction failed" reports a pause that freed nothing.
  /// Public and static for the same reason `isShellTool` is - a question about
  /// what Pi reported, answerable without a widget tree.
  static String compactionLabel(PiCompaction c) {
    if (c.failed) return c.aborted ? 'Compaction stopped' : 'Compaction failed';
    return 'Context compacted';
  }

  /// Why Pi compacted, in the app's words.
  ///
  /// An unknown reason is passed through as Pi named it rather than dropped or
  /// replaced with a guess: a reason added in a newer Pi is still a fact about
  /// the conversation, and a fallback invented here would be the app claiming a
  /// cause it was not told. An empty reason says nothing, so it draws nothing.
  static String compactionReason(String reason) {
    switch (reason) {
      case 'threshold':
        return 'the conversation outgrew the model\u2019s context window';
      case 'manual':
        return 'a /compact was asked for';
      case 'overflow':
        return 'a request exceeded the context window';
      case '':
        return '';
      default:
        return reason;
    }
  }

  /// The measurement, in the only form that is honest about what it is: the
  /// context Pi replaced, and its own estimate of what is left after.
  ///
  /// `estimatedTokensAfter` is newer than `tokensBefore`, so a frame can carry
  /// only the first. Showing "195k replaced" instead of inventing the other half
  /// is the difference between reporting a number and reporting a guess.
  static String compactionTokens(int? before, int? after) {
    if (before == null) return '';
    if (after == null) return '${formatTokens(before)} replaced';
    return '${formatTokens(before)} \u2192 ${formatTokens(after)}';
  }

  /// A tool's result.
  ///
  /// An editing tool's result is a sentence about the file - "Successfully
  /// replaced 2 block(s)." - and it used to be drawn as a code block because
  /// `_looksLikeCode` matched the `k(` in `block(s)`. A status line in a card
  /// whose whole point is the two diff blocks above it gets neither: no code
  /// block, no syntax colours, no output green. Plain text, in the same quieter
  /// colour the path above it is drawn in.
  ///
  /// A command's output keeps all of that. It *is* content, and the green is the
  /// app's signal for "this is what came back", not a style.
  Widget _buildToolResult(PiTool tool, ChatPalette palette) {
    final result = tool.result!;
    final source =
        result.length > 800 ? '${result.substring(0, 800)}…' : result;

    if (isEditTool(tool)) {
      // "Error: Could not find oldText in …" is the one status line in a card
      // that must not be quiet, so it is the one that isn't.
      final failed =
          RegExp(r'^\s*(error|failed)\b', caseSensitive: false).hasMatch(source);
      return Text(
        source,
        style: TextStyle(
          fontSize: _font(12),
          height: 1.4,
          color: failed ? palette.toolError : palette.toolText,
        ),
      );
    }

    if (!_looksLikeCode(source)) {
      return Text(
        source,
        style: TextStyle(
            fontSize: _font(11),
            fontFamily: 'JetBrainsMono',
            color: palette.toolResult),
      );
    }

    return HighlightedCode(
      source,
      isDark: palette.isDark,
      // The same surfaces as every other block in the reply. Forcing a warm
      // literal over tool output is what used to make it look like it belonged
      // to a different app; these come off the same palette as the card around
      // them, which is the only way that could be true.
      textStyle: TextStyle(
        fontFamily: 'JetBrainsMono',
        fontSize: _font(11),
        color: palette.codeForeground,
      ),
      background: palette.codeBackground,
    );
  }

  static bool _looksLikeCode(String source) {
    if (source.contains('\n')) return true;
    return RegExp(r'[{}<>;]|\[\w|\w\(').hasMatch(source);
  }
}

/// One picture in the chat, at the size a bubble has room for.
///
/// A widget rather than a method on the bubble, for a reason the cache makes
/// real: a bubble body is a cached subtree, so a tap handler written by
/// `ChatBubble.build` is a closure made whenever that body was first built - and
/// by the time the picture is tapped, the element it captured is long gone (the
/// message scrolled out of the list and back). A widget's own `build` runs again
/// when the cached subtree is mounted, so the context a tap is made with is the
/// one that is on screen. `_LinkBuilder._handleLinkTap` and `_copyMessage` are
/// the same rule from the other side: one takes no context at all, the other
/// asks whether it still has one.
///
/// Tapping opens [openChatImage] - the whole screen, because a thumbnail is
/// unreadable at exactly the size the chat has room for.
class _ImageThumbnail extends StatelessWidget {
  final PiImage image;
  final ChatPalette palette;
  final double fontScale;

  const _ImageThumbnail({
    required this.image,
    required this.palette,
    required this.fontScale,
  });

  double _font(double base) => base * fontScale;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => openChatImage(context, image),
      borderRadius: BorderRadius.circular(8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: _drawImage(),
      ),
    );
  }

  /// Draw the stored image, or say that it could not be drawn.
  ///
  /// The base64 is what Pi stored, so a `FormatException` here means the stored
  /// value is not what it claims to be - which is a thing worth showing rather
  /// than a thing to fail a bubble over.
  Widget _drawImage() {
    try {
      return Image.memory(
        base64Decode(image.base64Data),
        width: _thumbnailSize,
        height: _thumbnailSize,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _unreadable(),
      );
    } on FormatException {
      return _unreadable();
    }
  }

  static const double _thumbnailSize = 160;

  /// A stored image the app cannot draw.
  ///
  /// The name and size are still worth showing: the message was sent, and the
  /// model saw it or refused it. Saying the thumbnail failed is not the same as
  /// hiding the message.
  Widget _unreadable() {
    return Container(
      width: _thumbnailSize,
      height: 100,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        border: Border.all(color: palette.outline),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.image_not_supported_outlined, size: 22),
          const SizedBox(height: 4),
          Text(
            image.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: _font(11)),
          ),
        ],
      ),
    );
  }
}

/// Cache of rendered bubble bodies, keyed by a signature of the message content,
/// theme and text size. Bounded so a long chat cannot grow memory without limit.
class _BubbleBodyCache {
  static final LinkedHashMap<int, List<Widget>> _entries =
      LinkedHashMap<int, List<Widget>>();
  /// Increased to 200 entries for better performance in longer conversations.
  static const int _maxEntries = 200;


  static List<Widget>? lookup(int key) {
    final value = _entries.remove(key);
    if (value != null) _entries[key] = value; // keep as most recently used
    return value;
  }

  static void store(int key, List<Widget> value) {
    if (_entries[key] == value) return;
    _entries[key] = value;
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }
}

/// Renders fenced code blocks with syntax highlighting (colour formatting),
/// using the fence's language info string when present.
class _HighlightCodeBuilder extends MarkdownElementBuilder {
  _HighlightCodeBuilder({
    required this.isDark,
    required this.fontSize,
    this.background,
    this.foreground,
  });

  final bool isDark;
  final double fontSize;

  /// The bubble's own surfaces, so a fenced block is painted from the scheme the
  /// rest of the reply is. Left null, the highlighter falls back to the code
  /// theme's background - which is what the file viewer does, and should keep
  /// doing: there the code *is* the page.
  final Color? background;
  final Color? foreground;

  String? _language;

  @override
  bool isBlockElement() => true;

  @override
  void visitElementBefore(md.Element element) {
    // The markdown parser puts the fence language on the inner <code>
    // element as class="language-<lang>".
    _language = null;
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is md.Element && child.tag == 'code') {
        final cls = child.attributes['class'] ?? '';
        final match = RegExp(r'language-([\w#+-]+)').firstMatch(cls);
        if (match != null) {
          _language = match.group(1);
        }
      }
    }
  }

  @override
  Widget visitText(md.Text text, TextStyle? preferredStyle) {
    // Fences without an info string (```) get auto-detected by the
    // highlighter; unknown content falls back to plain monospace text.
    return HighlightedCode(
      text.text,
      language: _language,
      isDark: isDark,
      textStyle: TextStyle(fontSize: fontSize, color: foreground),
      background: background,
    );
  }
}

/// Renders markdown links as clickable, styled links.
class _LinkBuilder extends MarkdownElementBuilder {
  _LinkBuilder({required this.color, required this.fontSize});

  /// The link colour of the scheme the bubble is rendered in - a link used to be
  /// the one blue in the app whatever the rest of it had been changed to.
  final Color color;
  final double fontSize;

  @override
  Widget visitText(md.Text text, TextStyle? preferredStyle) {
    return Text(text.text, style: preferredStyle);
  }

  @override
  Widget visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    // Extract the href from the link element
    final href = element.attributes['href'] ?? '';
    
    // Extract the link text from children
    final textContent = element.textContent;

    if (href.isEmpty) {
      return Text(textContent, style: preferredStyle);
    }

    // Style for links: underlined, in the colour the current scheme uses for
    // something interactive.
    final linkStyle = TextStyle(
      fontSize: fontSize,
      color: color,
      decoration: TextDecoration.underline,
      decorationThickness: 1.0,
    );

    return InkWell(
      onTap: () => _handleLinkTap(href),
      child: Text(
        textContent,
        style: linkStyle,
      ),
    );
  }

  /// Opens the link in a new browser tab (web) or the system browser
  /// (mobile/desktop). url_launcher handles both targets.
  void _handleLinkTap(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    launchUrl(uri, mode: LaunchMode.externalApplication).catchError((e) {
      debugPrint('Could not launch $url: $e');
      // catchError's handler must return the future's value type (void), not the
      // Void return of debugPrint.
      return Future<bool>.value(true);
    });
  }
}

/// A slow breathing glow around the bubble Pi is still writing.
///
/// Only the wrapper animates: the reply is handed through as the builder's
/// `child`, so the cached Markdown body is never re-rendered for the sake of a
/// halo. Nothing runs while no reply is in flight - an inactive glow builds no
/// controller and no ticker, and the wrapper disappears entirely.
class _ProcessingGlow extends StatefulWidget {
  final Widget child;
  final Color color;

  /// True only for the reply currently being streamed.
  final bool active;

  /// The bubble's own corners, so the glow is its outline and not a rectangle
  /// drawn around it.
  final BorderRadius borderRadius;

  /// The live part of a run hangs off the finished part above it, and a halo
  /// painted over that would be a smudge across text someone is reading.
  final bool joinsPrevious;

  const _ProcessingGlow({
    required this.child,
    required this.color,
    required this.active,
    required this.borderRadius,
    required this.joinsPrevious,
  });

  @override
  State<_ProcessingGlow> createState() => _ProcessingGlowState();
}

class _ProcessingGlowState extends State<_ProcessingGlow>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _ProcessingGlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _sync();
  }

  /// The animation exists exactly while a reply is being written, and not one
  /// frame longer: a ticker left running behind a finished chat would repaint
  /// the chat forever for a cue that no longer means anything.
  void _sync() {
    if (widget.active) {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1400),
      )..repeat(reverse: true);
    } else {
      _controller?.dispose();
      _controller = null;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (!widget.active || controller == null) return widget.child;

    return AnimatedBuilder(
      animation: controller,
      child: widget.child,
      builder: (context, child) {
        // One curve driving spread, blur and opacity together, so the halo
        // breathes as a single thing rather than three values drifting apart.
        final t = Curves.easeInOut.transform(controller.value);
        final glow = Container(
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius,
            boxShadow: [
              BoxShadow(
                color: widget.color.withValues(alpha: 0.10 + 0.22 * t),
                blurRadius: 10 + 16 * t,
                spreadRadius: 1 + 4 * t,
              ),
            ],
          ),
          child: child,
        );
        return widget.joinsPrevious
            ? ClipRect(clipper: const _BelowTopEdge(), child: glow)
            : glow;
      },
    );
  }
}

/// Everything except what is above the box - less the pixel that closes the
/// seam between two segments.
class _BelowTopEdge extends CustomClipper<Rect> {
  const _BelowTopEdge();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-60, -1, size.width + 60, size.height + 60);

  @override
  bool shouldReclip(_BelowTopEdge oldClipper) => false;
}

/// One tool call as a line of the reply: what it did, and to what.
///
/// A tap opens the call in full - its arguments, its diff, what it printed - so
/// the line can afford to be one line. What the line itself has to answer is
/// whether the call *worked*, because that is what a person scanning a run is
/// checking: a failed one says so without being opened.
///
/// Its open state lives here, so like a folded diff it closes again once the
/// message has been scrolled well out of view.
class _ToolStepLine extends StatefulWidget {
  const _ToolStepLine({
    super.key,
    required this.tool,
    required this.palette,
    required this.fontScale,
    required this.images,
    required this.detail,
  });

  final PiTool tool;
  final ChatPalette palette;
  final double fontScale;
  final List<Widget> images;

  /// Built only when the step is open: a run is mostly steps nobody opens, and
  /// highlighting a file's worth of code for each would be the cost of the full
  /// view without its use.
  final Widget Function() detail;

  @override
  State<_ToolStepLine> createState() => _ToolStepLineState();
}

class _ToolStepLineState extends State<_ToolStepLine> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final step = describeStep(widget.tool);
    final failed = toolFailed(widget.tool);
    final edits = editsOf([widget.tool]);
    final added = edits.fold(0, (sum, e) => sum + e.added);
    final removed = edits.fold(0, (sum, e) => sum + e.removed);
    final size = 12.5 * widget.fontScale;
    final quiet = palette.fileLine;

    TextStyle count(Color color) => TextStyle(
        fontFamily: 'JetBrainsMono',
        fontSize: 12 * widget.fontScale,
        fontWeight: FontWeight.w700,
        color: color);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => setState(() => _open = !_open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Row(
                children: [
                  Icon(
                    failed
                        ? Icons.error_outline
                        : TurnStatusRow.iconFor(step.kind),
                    size: 16,
                    color: failed ? palette.error : quiet,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                            text: step.verb,
                            style: TextStyle(fontSize: size, color: quiet)),
                        if (step.target.isNotEmpty)
                          TextSpan(
                            text: ' ${step.target}',
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: size - 0.5,
                              color: palette.assistantBody,
                            ),
                          ),
                      ]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (failed) ...[
                    const SizedBox(width: 8),
                    Text('failed',
                        style: TextStyle(
                            fontSize: size,
                            fontWeight: FontWeight.w600,
                            color: palette.error)),
                  ],
                  if (added > 0) ...[
                    const SizedBox(width: 8),
                    Text('+$added', style: count(palette.addedOnBubble)),
                  ],
                  if (removed > 0) ...[
                    const SizedBox(width: 8),
                    Text('\u2212$removed', style: count(palette.removedOnBubble)),
                  ],
                  const SizedBox(width: 4),
                  Icon(_open ? Icons.expand_less : Icons.expand_more,
                      size: 16, color: quiet),
                ],
              ),
            ),
          ),
        ),
        ...widget.images,
        if (_open)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: widget.detail(),
          ),
      ],
    );
  }
}

/// How much of a compaction summary is open by default.
///
/// Lower than a tool output's fold because this is prose, not a log: six lines
/// of a summary is already the shape of what Pi kept, and the fold exists to
/// keep a hundred-line document from being the tallest thing on the phone.
const int _compactionPreviewLines = 6;

/// The summary Pi wrote for the conversation it just replaced, folded.
///
/// The fold is the same shape as `DiffBlock` for the same reason, with its own
/// budget: a real summary is a hundred-plus lines of everything the agent read,
/// which is worth having here and is not worth a screen of it. How much is hidden
/// is in the control before the tap, because a record that does not say it was
/// cut is one you have to distrust wholesale.
///
/// The markdown itself is rendered by [render] - the same builder a reply uses -
/// so a summary that contains a list or a table is drawn as one. It is passed in
/// rather than rebuilt here because the reply's renderer is the one that knows the
/// palette, the code theme and the table widths.
class _CompactionSummary extends StatefulWidget {
  const _CompactionSummary({
    required this.summary,
    required this.linkColor,
    required this.render,
  });

  final String summary;
  final Color linkColor;

  /// Renders a piece of the summary as the markdown it is.
  ///
  /// Handed in rather than rebuilt here because the reply's builder is the one
  /// that knows the palette, the code theme and the table widths - and because
  /// it is the same builder, so a summary with a list or a table in it is drawn
  /// exactly like a reply that has one.
  final Widget Function(BuildContext context, String text) render;

  @override
  State<_CompactionSummary> createState() => _CompactionSummaryState();
}

class _CompactionSummaryState extends State<_CompactionSummary> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final lines = widget.summary.split('\n');
    // Blank lines do not count towards the fold: a summary written with a blank
    // line between every heading would fold at its whitespace.
    final contentLines = lines.where((line) => line.trim().isNotEmpty).length;
    final long = contentLines > _compactionPreviewLines;
    if (!long) return widget.render(context, widget.summary);

    final shown = _open
        ? widget.summary
        : _firstLines(lines, _compactionPreviewLines);
    final hidden = contentLines - _compactionPreviewLines;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        widget.render(context, shown),
        // The cut is said where the cut is. The reader is at the bottom of what
        // they can see, and that is where "there is more of this" has to land.
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => setState(() => _open = !_open),
            style: TextButton.styleFrom(
              foregroundColor: widget.linkColor,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              textStyle: const TextStyle(
                  fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
            child: Text(_open
                ? 'show the first $_compactionPreviewLines lines'
                : 'show the full summary ($hidden more lines)'),
          ),
        ),
      ],
    );
  }

  /// The first [count] non-blank lines, keeping the blanks between them.
  ///
  /// Rendering a prefix rather than a re-joined list is the difference between
  /// folding a document and mangling it: this is markdown, and dropping its blank
  /// lines would change which blocks it is.
  static String _firstLines(List<String> lines, int count) {
    final out = <String>[];
    var kept = 0;
    for (final line in lines) {
      if (kept >= count) break;
      out.add(line);
      if (line.trim().isNotEmpty) kept++;
    }
    return out.join('\n');
  }
}

/// Which way a piece of text moves in a tool call: into the file, or out of it.
enum _Diff {
  added('+'),
  removed('-');

  const _Diff(this.sign);

  final String sign;
}

/// A named half of a diff, in the order they are shown.
class _DiffSlot {
  const _DiffSlot(this.key, this.direction);

  final String key;
  final _Diff direction;
}

/// The argument names that mean "the text going into a file", and which way it
/// goes. These are the names the tools in this app's Pi actually use; the two
/// spellings of an edit's halves are the same meaning said differently.
const Map<String, _Diff> _textArgs = {
  'newText': _Diff.added,
  'oldText': _Diff.removed,
  'new_str': _Diff.added,
  'old_str': _Diff.removed,
  'content': _Diff.added,
  'text': _Diff.added,
};

const List<_DiffSlot> _diffSlots = [
  _DiffSlot('oldText', _Diff.removed),
  _DiffSlot('newText', _Diff.added),
];
