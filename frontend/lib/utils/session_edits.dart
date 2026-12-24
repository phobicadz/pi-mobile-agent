import 'dart:math' as math;

import '../models/pi_models.dart';
import 'tool_step.dart';

/// One change to one file: the text that came out and the text that went in.
/// Either half can be empty.
class EditHunk {
  EditHunk({this.removed = '', this.added = ''})
      : counts = _countChanged(removed, added);

  final String removed;
  final String added;

  /// Both halves without the indentation every line of them shares. Code quoted
  /// from deep inside a widget tree is mostly indentation, and on a phone that
  /// is the width its lines would otherwise wrap for.
  late final EditHunk dedented = _dedent();

  EditHunk _dedent() {
    final indents = [
      for (final line in '$removed\n$added'.split('\n'))
        if (line.trim().isNotEmpty) line.length - line.trimLeft().length,
    ];
    final shared = indents.isEmpty ? 0 : indents.reduce(math.min);
    if (shared == 0) return this;
    String strip(String text) => text
        .split('\n')
        .map((line) => line.length < shared ? '' : line.substring(shared))
        .join('\n');
    return EditHunk(removed: strip(removed), added: strip(added));
  }

  /// Lines that actually changed, not lines quoted. An `edit` carries the
  /// context around a change in both halves, so counting the halves would
  /// report a one-line fix as "+5 -5".
  final ({int added, int removed}) counts;
}

/// Everything Pi did to one file in this conversation.
class FileEdit {
  FileEdit(this.path);

  final String path;
  final List<EditHunk> hunks = [];

  /// The last call replaced the file's whole text (`write`).
  bool whole = false;

  int get added => hunks.fold(0, (sum, h) => sum + h.counts.added);
  int get removed => hunks.fold(0, (sum, h) => sum + h.counts.removed);
}

/// Whether a call changed a file: an editing call that finished and worked.
/// One still running, stopped, or refused by the tool has changed nothing.
bool didEdit(PiTool tool) =>
    tool.result != null && isEditTool(tool) && !toolFailed(tool);

/// The files [tools] changed, one entry per file, in the order each was first
/// touched.
///
/// Read from Pi's own calls, so a file changed by a *command* - a formatter, a
/// code generator, `git checkout` - is not here: what a command changes is not
/// knowable from its arguments, and the pane says so rather than guessing.
List<FileEdit> editsOf(Iterable<PiTool> tools, {String? cwd}) {
  final byPath = <String, FileEdit>{};
  for (final tool in tools) {
    if (!didEdit(tool)) continue;
    for (final (path, hunk, whole) in _hunksOf(tool)) {
      final file =
          byPath.putIfAbsent(relativeTo(cwd, path), () => FileEdit(path));
      // A write replaces everything before it, so the earlier hunks describe a
      // file that no longer exists.
      if (whole) file.hunks.clear();
      file.whole = whole || file.whole;
      file.hunks.add(hunk);
    }
  }
  return byPath.values.toList();
}

/// [path] as seen from [cwd] when it is inside it, with forward slashes.
///
/// Pi names the same file both ways in one conversation - `lib/a.dart` in one
/// call and its absolute path in the next - and that is one file.
String relativeTo(String? cwd, String path) {
  var clean = path.replaceAll(r'\', '/');
  final root = cwd?.replaceAll(r'\', '/');
  if (root != null && root.isNotEmpty && clean.startsWith('$root/')) {
    clean = clean.substring(root.length + 1);
  }
  return clean.startsWith('./') ? clean.substring(2) : clean;
}

typedef _FileHunk = (String path, EditHunk hunk, bool whole);

/// Parsed once per call. The badge, the pane and the chat all ask on every
/// message change, which while Pi is streaming is every frame, and a finished
/// call never changes.
final Expando<List<_FileHunk>> _parsed = Expando();

List<_FileHunk> _hunksOf(PiTool tool) => _parsed[tool] ??= _parse(tool);

List<_FileHunk> _parse(PiTool tool) {
  if (isPatchTool(tool.name)) {
    return [
      for (final patch in tool.arguments.values.whereType<String>())
        ..._parsePatch(patch),
    ];
  }

  final files = filesNamedBy(tool);
  if (files.isEmpty) return const [];
  final path = files.first;
  final args = tool.arguments;
  final edits = args['edits'];

  String text(Map<dynamic, dynamic> from, List<String> keys) {
    for (final key in keys) {
      if (from[key] is String) return from[key] as String;
    }
    return '';
  }

  EditHunk pair(Map<dynamic, dynamic> from) => EditHunk(
        removed: text(from, const ['oldText', 'old_str']),
        added: text(from, const ['newText', 'new_str']),
      );

  if (edits is List && edits.isNotEmpty) {
    return [
      for (final edit in edits.whereType<Map>()) (path, pair(edit), false)
    ];
  }
  if (args.containsKey('content') || args.containsKey('text')) {
    return [
      (path, EditHunk(added: text(args, const ['content', 'text'])), true)
    ];
  }
  return [(path, pair(args), false)];
}

List<_FileHunk> _parsePatch(String patch) {
  final out = <_FileHunk>[];
  String? path;
  var removed = <String>[], added = <String>[];

  void flush() {
    if (path != null && (removed.isNotEmpty || added.isNotEmpty)) {
      out.add((
        path,
        EditHunk(removed: removed.join('\n'), added: added.join('\n')),
        false
      ));
    }
    removed = [];
    added = [];
  }

  for (final line in patch.split('\n')) {
    final file = patchFileLine.firstMatch(line);
    if (file != null) {
      flush();
      path = file.group(1);
    } else if (line.startsWith('@@')) {
      flush();
    } else if (line.startsWith('-')) {
      removed.add(line.substring(1));
    } else if (line.startsWith('+')) {
      added.add(line.substring(1));
    }
  }
  flush();
  return out;
}

({int added, int removed}) _countChanged(String before, String after) {
  List<String> lines(String text) {
    if (text.isEmpty) return const [];
    final split = text.split('\n');
    // A trailing newline ends the last line; it does not start another.
    if (split.last.isEmpty) split.removeLast();
    return split;
  }

  final a = lines(before), b = lines(after);
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    start++;
  }
  var endA = a.length, endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  final n = endA - start, m = endB - start;

  // shortcut: past this size the unchanged middle counts as changed. The exact
  // answer is quadratic, and this runs on the UI thread of a phone.
  if (n * m > 250000) return (added: m, removed: n);

  // Longest common subsequence of what is left: the lines that stayed.
  var previous = List.filled(m + 1, 0);
  for (var i = 0; i < n; i++) {
    final row = List.filled(m + 1, 0);
    for (var j = 0; j < m; j++) {
      row[j + 1] = a[start + i] == b[start + j]
          ? previous[j] + 1
          : math.max(previous[j + 1], row[j]);
    }
    previous = row;
  }
  return (added: m - previous[m], removed: n - previous[m]);
}
