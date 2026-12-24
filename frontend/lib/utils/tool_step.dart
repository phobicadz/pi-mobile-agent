import '../models/pi_models.dart';
import '../models/turn_progress.dart';

/// What a tool call *is*, asked of its name and its arguments.
///
/// These are questions about the wire format rather than about a widget: the
/// chat draws a call as a step, the Edits pane lists the files it changed, and
/// the busy line picks an icon for it. One answer each, in one place, so the
/// three cannot disagree about whether something was an edit.

/// The argument names that mean "the file this is about", which is the only
/// honest way to know what language its text is written in.
const List<String> toolPathArgs = [
  'path',
  'file_path',
  'filePath',
  'filename',
  'file',
];

/// The argument names whose value is text going into, or out of, a file.
const Set<String> toolTextArgs = {
  'newText',
  'oldText',
  'new_str',
  'old_str',
  'content',
  'text',
};

/// A patch's own saying of which file it is about.
///
/// `*** Add File:` / `*** Update File:` / `*** Delete File:` is how a patch
/// names them, and `apply_patch` is a call whose arguments are the patch and no
/// path - so the file has to be read out of the text to be reported at all.
final RegExp patchFileLine = RegExp(
    r'^\s*\*\*\*\s*(?:Add|Update|Delete|Move)\s+File:\s*(.+?)\s*$',
    multiLine: true);

/// A tool whose arguments are a command line.
///
/// Pi's is `bash`. The rest are the same thing said differently by whatever is
/// driving the agent, and it is the arguments that matter.
bool isShellTool(String name) => const {
      'bash',
      'shell',
      'sh',
      'zsh',
      'exec',
      'execute',
      'run',
      'run_command',
      'terminal',
      'command',
    }.contains(name.toLowerCase());

bool isPatchTool(String name) =>
    const {'apply_patch', 'patch'}.contains(name.toLowerCase());

/// A tool whose arguments *are* the file's text.
///
/// By name, and by shape: a tool that carries an edit pair is an edit whatever
/// it is called.
bool isEditTool(PiTool tool) {
  const names = {
    'edit',
    'multiedit',
    'write',
    'create',
    'str_replace',
    'search_replace',
    'apply_patch',
  };
  if (names.contains(tool.name)) return true;
  return tool.arguments.keys.any(toolTextArgs.contains);
}

/// Whether a finished call reported that it did not work.
///
/// Pi's own flag first. The text is the fallback for an editing tool, whose
/// result is one status line: "Error: Could not find oldText in ...".
bool toolFailed(PiTool tool) =>
    tool.isError ||
    (isEditTool(tool) &&
        RegExp(r'^\s*(error|failed)\b', caseSensitive: false)
            .hasMatch(tool.result ?? ''));

/// The files a call names, each once, in the order it names them.
List<String> filesNamedBy(PiTool tool) {
  final found = <String>[];
  void add(Object? value) {
    if (value is! String) return;
    final path = value.trim();
    if (path.isNotEmpty && !found.contains(path)) found.add(path);
  }

  for (final key in toolPathArgs) {
    add(tool.arguments[key]);
  }
  if (isPatchTool(tool.name)) {
    for (final value in tool.arguments.values.whereType<String>()) {
      for (final match in patchFileLine.allMatches(value)) {
        add(match.group(1));
      }
    }
  }
  return found;
}

/// The last segment of a path, whichever way its slashes lean.
String baseName(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

/// Picks the icon for a tool: a book for reading a file, a pad and pen for
/// writing one, a terminal for a command, a magnifier for a search.
ActivityKind activityForTool(String name) {
  const readers = {'read', 'ls', 'list_dir', 'view', 'open', 'tail'};
  const writers = {
    'write',
    'edit',
    'multiedit',
    'create',
    'patch',
    'apply_patch'
  };
  const commands = {'bash', 'shell', 'exec', 'run', 'process'};
  const searches = {'grep', 'find', 'glob', 'ripgrep', 'ast_grep'};
  const network = {'web_fetch', 'fetch', 'web_search', 'browser'};
  if (readers.contains(name)) return ActivityKind.reading;
  if (writers.contains(name)) return ActivityKind.editingFile;
  if (commands.contains(name)) return ActivityKind.runningCommand;
  if (searches.contains(name)) return ActivityKind.searching;
  if (network.contains(name)) return ActivityKind.browsing;
  return ActivityKind.tool;
}

/// A call as one line of the chat: `Edited git_status_chip.dart`.
typedef ToolStep = ({ActivityKind kind, String verb, String target});

ToolStep describeStep(PiTool tool) {
  final files = filesNamedBy(tool);
  final kind = isShellTool(tool.name)
      ? ActivityKind.runningCommand
      : isEditTool(tool) && files.isNotEmpty
          ? ActivityKind.editingFile
          : activityForTool(tool.name);

  final fileTarget = files.isEmpty
      ? ''
      : files.length == 1
          ? baseName(files.first)
          : '${baseName(files.first)} and ${files.length - 1} more';

  switch (kind) {
    case ActivityKind.runningCommand:
      return (kind: kind, verb: 'Ran', target: _firstText(tool));
    case ActivityKind.editingFile:
      // `write` replaces the whole file and does not say whether there was one,
      // so the line does not claim that it was created.
      final whole = const {'write', 'create'}.contains(tool.name);
      return (kind: kind, verb: whole ? 'Wrote' : 'Edited', target: fileTarget);
    case ActivityKind.reading:
      final listing = const {'ls', 'list_dir'}.contains(tool.name);
      return (
        kind: kind,
        verb: listing ? 'Listed' : 'Read',
        target: fileTarget
      );
    case ActivityKind.searching:
      return (kind: kind, verb: 'Searched', target: _firstText(tool));
    case ActivityKind.browsing:
      return (kind: kind, verb: 'Fetched', target: _firstText(tool));
    default:
      // A tool this app has no verb for is called what Pi calls it.
      final text = _firstText(tool);
      return (
        kind: kind,
        verb: tool.name,
        target: text.isNotEmpty ? text : fileTarget
      );
  }
}

/// The first line of what a call was asked to do.
///
/// The argument that carries the request leads even when it is not the first
/// one: a `description` beside a `command` is a note about it.
String _firstText(PiTool tool) {
  const leading = [
    'command',
    'cmd',
    'script',
    'shell',
    'code',
    'pattern',
    'query',
    'url'
  ];
  final values = [
    for (final key in leading) tool.arguments[key],
    for (final entry in tool.arguments.entries)
      if (!leading.contains(entry.key) && !toolPathArgs.contains(entry.key))
        entry.value,
  ];
  for (final value in values.whereType<String>()) {
    for (final line in value.split('\n')) {
      if (line.trim().isNotEmpty) return line.trim();
    }
  }
  return '';
}
