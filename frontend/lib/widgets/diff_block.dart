import 'package:flutter/material.dart';

import '../utils/chat_palette.dart';
import '../utils/code_highlight.dart';

/// A diff block is rounded on the side away from its bar and square against it.
const BorderRadius _diffRadius = BorderRadius.only(
  topRight: Radius.circular(6),
  bottomRight: Radius.circular(6),
);

/// How many lines of a tool call's text are shown before the rest is offered.
///
/// Long enough to see what a change *is* - the shape of a diff is in its first
/// few lines - and short enough that a `write` of a 400-line file does not push
/// the rest of the conversation off a phone screen while you read it.
const int _previewLines = 12;

/// A block of a tool call's text, folded when it is long.
///
/// The card's job is to say what changed. A whole file's worth of text in it says
/// that worse than the first dozen lines and a number do: you have to scroll the
/// card to find out how big the change was, and the rest of the chat is off
/// screen while you do. The count is in the control before you tap it, because
/// how much you are about to open is the question you ask first.
///
/// The bar is a border on a wrapper rather than a column in a Row: a Row with
/// `CrossAxisAlignment.stretch` inside a Column is asked for a height it is never
/// given, and the whole card fails to lay out.
class DiffBlock extends StatefulWidget {
  const DiffBlock({
    super.key,
    this.sign,
    required this.source,
    required this.language,
    required this.palette,
    required this.signal,
    required this.background,
    required this.fontScale,
  });

  /// `+` or `−`, drawn in a gutter in place of the coloured bar. For where the
  /// block has no label above it: which way the text moved must not be said by
  /// colour alone.
  final String? sign;

  final String source;
  final String? language;
  final ChatPalette palette;
  final Color signal;
  final Color background;
  final double fontScale;

  @override
  State<DiffBlock> createState() => _DiffBlockState();
}

class _DiffBlockState extends State<DiffBlock> {
  bool _open = false;

  double _font(double base) => base * widget.fontScale;

  @override
  Widget build(BuildContext context) {
    final lines = widget.source.split('\n');
    final long = lines.length > _previewLines;

    final sign = widget.sign;
    final code = HighlightedCode(
      long && !_open ? lines.take(_previewLines).join('\n') : widget.source,
      language: widget.language,
      isDark: widget.palette.isDark,
      textStyle: TextStyle(
        fontFamily: 'JetBrainsMono',
        fontSize: _font(12),
        color: widget.palette.codeForeground,
      ),
      background: widget.background,
      borderRadius: _diffRadius,
      padding: EdgeInsets.fromLTRB(sign == null ? 8 : 0, 6, 8, 6),
    );

    final block = sign == null
        // Square against the bar, rounded on the other side: the bar is the
        // block's edge, not a separate thing standing next to it.
        ? Container(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: widget.signal, width: 3)),
              borderRadius: _diffRadius,
            ),
            child: code,
          )
        : Container(
            decoration: BoxDecoration(
              color: widget.background,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 24,
                  padding: const EdgeInsets.only(top: 6),
                  alignment: Alignment.topCenter,
                  child: Text(sign,
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: _font(12),
                        fontWeight: FontWeight.w700,
                        color: legibleOn(widget.signal, widget.background),
                      )),
                ),
                Expanded(child: code),
              ],
            ),
          );

    if (!long) return block;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        block,
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => setState(() => _open = !_open),
            style: TextButton.styleFrom(
              // The scheme's link colour: this is the one thing in the card that
              // asks you to do something.
              foregroundColor: widget.palette.link,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              textStyle:
                  TextStyle(fontSize: _font(11.5), fontWeight: FontWeight.w600),
            ),
            child: Text(_open
                ? 'show the first $_previewLines lines'
                : 'show all ${lines.length} lines'),
          ),
        ),
      ],
    );
  }
}
