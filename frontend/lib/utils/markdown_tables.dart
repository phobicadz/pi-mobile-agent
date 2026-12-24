import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderBox, RenderTable;

/// A Markdown reply is one document, but a table in it is not text: it is a
/// grid, and a grid gets laid out by the width it is given.
///
/// Given a phone bubble, `Table` asks every column what it would like - and a
/// column with a sentence in it answers "as much as you have", because that is
/// what its intrinsic width measures *under the available width*. Four columns
/// giving the same answer share the bubble equally, so a three-character column
/// and a ninety-character one are both 73px wide, the long ones wrap into eight
/// lines each, and a table that says six things comes out a screen and a half
/// tall. That is what a table in this app looked like, and it is why scrolling
/// past one was slow: the work is proportional to the height.
///
/// So the tables are split out of the document and asked how wide they actually
/// need to be - measured from their own text, not from the space left over -
/// and given that width. When the bubble is wider than the table needs, nothing
/// here changes anything about how it looks. When it is not, the table scrolls
/// sideways instead of being crushed, which is what every other narrow reader
/// does, and what this app already does for a code block.
class MarkdownSegment {
  const MarkdownSegment({required this.source, required this.isTable});

  /// The Markdown source of this piece of the reply.
  final String source;

  /// Whether it is a table, which is the only thing that needs its own width.
  final bool isTable;
}

/// A GitHub-style table line: starts and ends with a pipe.
final RegExp _tableRow = RegExp(r'^ {0,3}\|.*\|\s*$');

/// The `|---|:--:|` line that says a table header has been read. A table is
/// only a table with one, and only after a blank line.
final RegExp _tableDelimiter = RegExp(r'^ {0,3}\|[\s:|-]+\|\s*$');

final RegExp _fence = RegExp(r'^\s*```');

/// Split a reply into the text and the tables, so each can be laid out as what
/// it is.
///
/// Only tables at the top level of the document are split out: an indented one
/// belongs to a list item or a blockquote and has to stay inside it to render
/// as that thing at all. A table inside a fenced block is code, not a table.
///
/// This is deliberately a line-level split rather than a re-parse of the
/// document. The Markdown parser is what it is; what is wrong is the width it
/// was handed, and a splitter that only cuts at the blank line before a table
/// header cannot mis-read anything the parser would not have read the same way.
List<MarkdownSegment> splitMarkdownTables(String source) {
  final lines = source.split('\n');
  final segments = <MarkdownSegment>[];
  final text = StringBuffer();
  var inFence = false;

  void flushText() {
    if (text.isEmpty) return;
    segments.add(MarkdownSegment(source: text.toString(), isTable: false));
    text.clear();
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];

    if (_fence.hasMatch(line)) {
      inFence = !inFence;
      text.writeln(line);
      i++;
      continue;
    }
    if (inFence) {
      text.writeln(line);
      i++;
      continue;
    }

    final startsTable = _tableRow.hasMatch(line) &&
        i + 1 < lines.length &&
        _tableDelimiter.hasMatch(lines[i + 1]) &&
        _blankBefore(lines, i);

    if (!startsTable) {
      text.writeln(line);
      i++;
      continue;
    }

    var end = i;
    while (end < lines.length && _tableRow.hasMatch(lines[end])) {
      end++;
    }
    flushText();
    segments.add(MarkdownSegment(
        source: lines.skip(i).take(end - i).join('\n'), isTable: true));
    i = end;
  }

  flushText();

  // A run of blank lines between two blocks is the space between them, not a
  // block. Kept as a piece of its own it is an empty MarkdownBody where a gap
  // was meant; joined to the block it follows, it is that gap.
  final joined = <MarkdownSegment>[];
  for (final segment in segments) {
    if (segment.source.trim().isEmpty && joined.isNotEmpty) {
      joined[joined.length - 1] = MarkdownSegment(
          source: '${joined.last.source}${segment.source}',
          isTable: joined.last.isTable);
    } else {
      joined.add(segment);
    }
  }
  return joined;
}

bool _blankBefore(List<String> lines, int index) {
  if (index == 0) return true;
  // A table that is not preceded by a blank line is not a table to the parser
  // either - it is the tail of a paragraph. Splitting there would invent a
  // structure the document does not have.
  if (lines[index - 1].trim().isNotEmpty) return false;

  // A blank line is only "top level" if what sits above it is not a list item.
  // A table indented under a bullet belongs to that bullet; lifting it out
  // would render it beside the list rather than inside it.
  for (var i = index - 1; i >= 0; i--) {
    if (lines[i].trim().isEmpty) continue;
    return !_listItem.hasMatch(lines[i]);
  }
  return true;
}

/// The line a table would have to be under to not be a table of its own.
final RegExp _listItem = RegExp(r'^\s*([-*+]|\d+\.)\s');

/// The columns of a table, as their raw cell text.
///
/// Raw, because the width a column needs depends on what is in it: a cell of
/// `code` is measured in a monospace face, which is wider than the same words
/// in the body face, and a column of them has to be wider.
List<List<String>> tableColumns(String source) {
  final rows = <List<String>>[];
  for (final line in source.split('\n')) {
    if (!_tableRow.hasMatch(line)) continue;
    final trimmed = line.trim();
    final cells = _splitCells(trimmed);
    if (cells.every((c) => RegExp(r'^[\s:|-]+$').hasMatch(c))) continue;
    rows.add(cells);
  }

  final columns = rows.isEmpty
      ? <List<String>>[]
      : List.generate(rows.first.length, (_) => <String>[]);
  for (final row in rows) {
    for (var c = 0; c < columns.length; c++) {
      columns[c].add(c < row.length ? row[c] : '');
    }
  }
  return columns;
}

/// Split a row on the pipes that are not escaped.
///
/// The outer pipes are the row's own brackets, not a separator: splitting a row
/// as it is written invents an empty column at the end of every table.
List<String> _splitCells(String row) {
  var body = row;
  if (body.startsWith('|')) body = body.substring(1);
  if (body.endsWith('|')) body = body.substring(0, body.length - 1);

  final out = <String>[];
  final buffer = StringBuffer();
  var escaped = false;
  for (var i = 0; i < body.length; i++) {
    final ch = body[i];
    if (escaped) {
      buffer.write(ch);
      escaped = false;
      continue;
    }
    if (ch == r'\') {
      escaped = true;
      continue;
    }
    if (ch == '|') {
      out.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.write(ch);
  }
  out.add(buffer.toString());
  return out;
}

/// How wide each column of a table wants to be: enough to hold its longest cell
/// on one line, with a floor so that a column of single characters is still one.
///
/// A column is measured as one text with a line per cell, not cell by cell.
/// Shaping text is most of what a table costs on a phone, and every separate
/// piece of it pays a price of its own before the first letter: this is one per
/// column where there used to be one per cell - on top of the one per cell that
/// drawing the table takes anyway.
///
/// Remembered, because the answer is asked for again on every token of a reply
/// that goes on after its table.
List<double> tableColumnWidths(
  String source, {
  required TextStyle bodyStyle,
  required TextStyle codeStyle,
  required EdgeInsets cellPadding,
  double floor = 48,
}) {
  final key = (source, bodyStyle.fontSize ?? 0);
  final known = _measured.remove(key);
  if (known != null) return _measured[key] = known;

  final widths = <double>[
    for (final cells in tableColumns(source))
      math.max(
        floor,
        _columnTextWidth(cells, bodyStyle, codeStyle) + cellPadding.horizontal,
      ),
  ];
  _measured[key] = widths;
  if (_measured.length > _maxMeasured) _measured.remove(_measured.keys.first);
  return widths;
}

const int _maxMeasured = 64;
final LinkedHashMap<(String, double), List<double>> _measured = LinkedHashMap();

double _columnTextWidth(List<String> cells, TextStyle body, TextStyle code) {
  final painter = TextPainter(
    text: TextSpan(style: body, children: [
      for (final (row, cell) in cells.indexed) ...[
        if (row > 0) const TextSpan(text: '\n'),
        ..._cellSpans(
          cell.trim(),
          row == 0 ? body.copyWith(fontWeight: FontWeight.w600) : body,
          code,
        ),
      ],
    ]),
    textDirection: ui.TextDirection.ltr,
  )..layout();
  final width = painter.maxIntrinsicWidth;
  painter.dispose();

  // An emoji's font arrives after the text that needs it, and is wider than what
  // stood in for it. The rest is rounding: a column a hair too narrow wraps.
  final emoji = cells.any(_emoji.hasMatch) ? (body.fontSize ?? 13) : 0;
  return width.ceilToDouble() + 1 + emoji;
}

final RegExp _emoji =
    RegExp(r'[\u2190-\u2BFF\u{1F000}-\u{1FAFF}]', unicode: true);

final RegExp _inline = RegExp(r'`([^`]+)`|\*\*(.+?)\*\*|\[([^\]]*)\]\([^)]*\)');

/// A cell's text in the faces it will be drawn in, its markup dropped. Code is
/// wider than the same words in the body face, and bold wider than plain; both
/// are how a column measured as plain text comes out too narrow for itself.
List<TextSpan> _cellSpans(String cell, TextStyle body, TextStyle code) {
  // What `strong` and links are drawn at in a reply: one step up from a cell.
  final larger = body.copyWith(fontSize: (body.fontSize ?? 13) * 14 / 13);
  final spans = <TextSpan>[];
  var from = 0;
  for (final match in _inline.allMatches(cell)) {
    if (match.start > from) {
      spans.add(TextSpan(text: cell.substring(from, match.start), style: body));
    }
    if (match.group(1) case final text?) {
      spans.add(TextSpan(text: text, style: code));
    } else if (match.group(2) case final text?) {
      spans.addAll(
          _cellSpans(text, larger.copyWith(fontWeight: FontWeight.bold), code));
    } else {
      spans.add(TextSpan(text: match.group(3), style: larger));
    }
    from = match.end;
  }
  if (from < cell.length) {
    spans.add(TextSpan(text: cell.substring(from), style: body));
  }
  return spans;
}

/// Share [width] between columns that asked for [wanted].
///
/// Room to spare is shared in proportion. Where there is not enough, a column
/// that asked for less than an even share gets what it asked for and the rest
/// divide what is left: it is the long columns that have somewhere to wrap.
List<double> fitColumns(List<double> wanted, double width) {
  final total = wanted.fold(0.0, (sum, w) => sum + w);
  if (total <= 0) return wanted;
  if (total <= width) return [for (final w in wanted) w * width / total];

  final out = List.filled(wanted.length, 0.0);
  final order = List.generate(wanted.length, (i) => i)
    ..sort((a, b) => wanted[a].compareTo(wanted[b]));
  var left = width;
  for (final (done, column) in order.indexed) {
    out[column] = math.min(wanted[column], left / (order.length - done));
    left -= out[column];
  }
  return out;
}

/// Gives each column of a table its own width, through the one setting the
/// Markdown style sheet has for all of them.
///
/// Known before the table is laid out, so nothing in it is measured again.
@immutable
class MeasuredColumnWidths extends TableColumnWidth {
  const MeasuredColumnWidths(this.widths);

  final List<double> widths;

  double _widthOf(Iterable<RenderBox> cells) {
    final table = cells.first.parent;
    if (table is! RenderTable) return 96;
    // The setting is not told which column it is being asked about; the top cell
    // of the column is what says so.
    final column = table.row(0).toList().indexOf(cells.first);
    return column >= 0 && column < widths.length ? widths[column] : 96;
  }

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      _widthOf(cells);

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      _widthOf(cells);

  // By value: a style sheet holding a new but equal one must not look like a
  // change, or every table in a reply is parsed again on each token of it.
  @override
  bool operator ==(Object other) =>
      other is MeasuredColumnWidths && listEquals(other.widths, widths);

  @override
  int get hashCode => Object.hashAll(widths);
}

/// A table, given the width it asked for.
///
/// [tableBuilder] renders the table with the columns it is handed: the caller
/// knows how a table is drawn here, and all this knows is how wide one needs to
/// be.
class MarkdownTableFrame extends StatelessWidget {
  const MarkdownTableFrame({
    super.key,
    required this.columnWidths,
    required this.tableBuilder,
  });

  /// How much wider than the space it was given a table is allowed to be.
  ///
  /// A bound, not a licence: the width a table actually wants is usually several
  /// screens of prose, and a reader is not going to swipe through that. Two and
  /// a half times the bubble is about a swipe and a half on a phone, which is a
  /// thing a person will do. Past the bound the long columns wrap.
  static const double _maxWidthMultiple = 2.5;

  /// The widths the table's own text asked for, from [tableColumnWidths].
  final List<double> columnWidths;

  final Widget Function(BuildContext context, MeasuredColumnWidths columns)
      tableBuilder;

  @override
  Widget build(BuildContext context) {
    final wanted = columnWidths.fold(0.0, (sum, width) => sum + width);

    return LayoutBuilder(
      builder: (context, constraints) {
        final available =
            constraints.hasBoundedWidth ? constraints.maxWidth : wanted;
        final width =
            wanted.clamp(available, available * _maxWidthMultiple).toDouble();
        final table = SizedBox(
          width: width,
          child: tableBuilder(
              context, MeasuredColumnWidths(fitColumns(columnWidths, width))),
        );
        if (width <= available) return table;
        return Scrollbar(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: table,
          ),
        );
      },
    );
  }
}
