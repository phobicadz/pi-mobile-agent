class PiState {
  final String? currentModel;

  /// The provider the current model belongs to. Pi's `set_model` takes a provider
  /// and a model id rather than one string, and this is also what labels the
  /// model Pi is actually using when it is not among the ones Pi offered.
  final String? currentModelProvider;
  final int? messageCount;
  final bool isProcessing;
  final String? systemPrompt;

  /// Directory the backend's Pi process is running in (reported by the backend;
  /// Pi's own RPC state does not include it).
  final String? cwd;

  /// Same directory, shortened to "~" / "~/..." for display.
  final String? cwdDisplay;

  /// Current git branch name, if the directory is a git repository, or null.
  final String? gitBranch;

  /// The rest of the git state behind that branch name - how the working tree
  /// actually looks. Shown in the app bar tooltip.
  final GitStatus? gitStatus;

  /// The display name of the conversation the live Pi is in, or null when it has
  /// none. Pi reports it in `get_state` as `sessionName` (omitted when unset),
  /// and it is what `rename_session` changes.
  final String? sessionName;

  /// The file the live Pi session is backed by. It is how the session picker
  /// knows which row is the conversation being had — the one it must not delete.
  final String? sessionFile;
  final Map<String, dynamic>? raw;

  PiState({
    this.currentModel,
    this.currentModelProvider,
    this.messageCount,
    this.isProcessing = false,
    this.systemPrompt,
    this.cwd,
    this.cwdDisplay,
    this.gitBranch,
    this.gitStatus,
    this.sessionName,
    this.sessionFile,
    this.raw,
  });

  factory PiState.fromJson(Map<String, dynamic> json) {
    // The backend reports the model as an object; its id and provider together
    // are what name a model to Pi.
    final model = json['model'];
    final modelId = model is Map ? model['id'] as String? : model as String?;

    return PiState(
      currentModel: modelId,
      currentModelProvider: model is Map ? model['provider'] as String? : null,
      messageCount: json['messageCount'] as int?,
      isProcessing: json['isStreaming'] as bool? ??
          json['isProcessing'] as bool? ??
          false,
      systemPrompt: json['systemPrompt'] as String?,
      cwd: json['cwd'] as String?,
      cwdDisplay: json['cwdDisplay'] as String?,
      gitBranch: json['gitBranch'] as String?,
      gitStatus: json['gitStatus'] is Map
          ? GitStatus.fromJson(Map<String, dynamic>.from(json['gitStatus'] as Map))
          : null,
      sessionName: json['sessionName'] as String?,
      sessionFile: json['sessionFile'] as String?,
      raw: json,
    );
  }

  PiState copyWith({
    String? currentModel,
    String? currentModelProvider,
    int? messageCount,
    bool? isProcessing,
    String? systemPrompt,
    String? cwd,
    String? cwdDisplay,
    String? gitBranch,
    GitStatus? gitStatus,
    String? sessionName,
    String? sessionFile,
  }) {
    return PiState(
      currentModel: currentModel ?? this.currentModel,
      currentModelProvider: currentModelProvider ?? this.currentModelProvider,
      messageCount: messageCount ?? this.messageCount,
      isProcessing: isProcessing ?? this.isProcessing,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      cwd: cwd ?? this.cwd,
      cwdDisplay: cwdDisplay ?? this.cwdDisplay,
      gitBranch: gitBranch ?? this.gitBranch,
      gitStatus: gitStatus ?? this.gitStatus,
      sessionName: sessionName ?? this.sessionName,
      sessionFile: sessionFile ?? this.sessionFile,
      raw: raw,
    );
  }
}

/// The working-tree state of a git repository, as the backend read it from
/// `git status --branch --porcelain`.
///
/// Counts, not paths: the app bar has room for "3 files changed", and a list of
/// paths belongs in the file browser. The one thing worth naming in full is the
/// branch itself.
class GitStatus {
  final String branch;

  /// No branch is checked out - a detached HEAD. The branch name is empty then.
  final bool detached;

  /// The remote-tracking branch this one is compared against, e.g. `origin/main`.
  final String? upstream;

  /// Commits this branch has that upstream does not, and the other way round.
  final int ahead;
  final int behind;

  /// Files with something recorded in the index, files changed in the working
  /// tree, and files git has never seen. A file in both counts once per column:
  /// half-committed work is genuinely two things.
  final int staged;
  final int modified;
  final int untracked;

  /// Files a merge or rebase left for a human to settle.
  final int conflicted;

  GitStatus({
    required this.branch,
    this.detached = false,
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.staged = 0,
    this.modified = 0,
    this.untracked = 0,
    this.conflicted = 0,
  });

  factory GitStatus.fromJson(Map<String, dynamic> json) {
    int count(Object? value) => value is int ? value : 0;
    return GitStatus(
      branch: json['branch'] as String? ?? '',
      detached: json['detached'] as bool? ?? false,
      upstream: json['upstream'] as String?,
      ahead: count(json['ahead']),
      behind: count(json['behind']),
      staged: count(json['staged']),
      modified: count(json['modified']),
      untracked: count(json['untracked']),
      conflicted: count(json['conflicted']),
    );
  }

  int get changedFiles => staged + modified + untracked;

  bool get clean => changedFiles == 0 && conflicted == 0;

  /// The tooltip text: what the branch is doing, then what the tree holds.
  ///
  /// Built as sentences rather than a table because a tooltip is one short
  /// block of text, and the interesting part comes first - a branch that is
  /// mid-rebase or 5 commits ahead is the thing you want to know before you
  /// ask how many files are dirty.
  String describe() {
    final parts = <String>[];

    parts.add(detached
        ? 'Detached HEAD - no branch checked out'
        : 'Branch ${branch.isEmpty ? '(unknown)' : branch}');
    if (upstream != null && upstream!.isNotEmpty) {
      if (ahead > 0 && behind > 0) {
        parts.add('$upstream: $ahead ahead, $behind behind');
      } else if (ahead > 0) {
        parts.add('$ahead committed, not pushed to $upstream');
      } else if (behind > 0) {
        parts.add('$behind behind $upstream - pull to catch up');
      } else {
        parts.add('up to date with $upstream');
      }
    } else if (!detached) {
      parts.add('no upstream configured');
    }

    if (conflicted > 0) {
      parts.add('$conflicted file${conflicted == 1 ? '' : 's'} in conflict');
    }
    if (clean) {
      parts.add('working tree clean');
    } else {
      final bits = <String>[];
      if (staged > 0) bits.add('$staged staged');
      if (modified > 0) bits.add('$modified modified');
      if (untracked > 0) bits.add('$untracked untracked');
      parts.add(bits.join(', '));
    }

    return parts.join('\n');
  }
}

/// Token usage of one assistant response, exactly as Pi reports it.
///
/// Pi sends this on every `message_update` (`usage`) and on the finished
/// assistant message (`message.usage`). It is cumulative **for the current
/// assistant response only** — the next tool round starts a fresh count — so
/// turn totals are accumulated from the completed responses, not from the
/// streaming frames. Some providers report zeros until the response completes;
/// callers should fall back to a streamed-character estimate then.
class PiUsage {
  final int input;
  final int output;
  final int cacheRead;
  final int cacheWrite;
  final int totalTokens;

  /// Tokens spent on extended thinking, when the provider reports them.
  final int reasoning;
  final double cost;

  const PiUsage({
    this.input = 0,
    this.output = 0,
    this.cacheRead = 0,
    this.cacheWrite = 0,
    this.totalTokens = 0,
    this.reasoning = 0,
    this.cost = 0,
  });

  static const PiUsage zero = PiUsage();

  factory PiUsage.fromJson(dynamic json) {
    if (json is! Map) return zero;
    final cost = json['cost'];
    return PiUsage(
      input: _asInt(json['input']),
      output: _asInt(json['output']),
      cacheRead: _asInt(json['cacheRead']),
      cacheWrite: _asInt(json['cacheWrite']),
      totalTokens: _asInt(json['totalTokens'] ?? json['total']),
      reasoning: _asInt(json['reasoning']),
      cost: cost is Map ? _asDouble(cost['total']) : 0,
    );
  }

  bool get isEmpty =>
      input == 0 &&
      output == 0 &&
      cacheRead == 0 &&
      cacheWrite == 0 &&
      totalTokens == 0;

  /// Anything the model produced for this response, thinking included.
  int get produced => output;

  PiUsage operator +(PiUsage other) => PiUsage(
        input: input + other.input,
        output: output + other.output,
        cacheRead: cacheRead + other.cacheRead,
        cacheWrite: cacheWrite + other.cacheWrite,
        totalTokens: totalTokens + other.totalTokens,
        reasoning: reasoning + other.reasoning,
        cost: cost + other.cost,
      );

  @override
  bool operator ==(Object other) =>
      other is PiUsage &&
      other.input == input &&
      other.output == output &&
      other.cacheRead == cacheRead &&
      other.cacheWrite == cacheWrite &&
      other.totalTokens == totalTokens &&
      other.reasoning == reasoning &&
      other.cost == cost;

  @override
  int get hashCode => Object.hash(
      input, output, cacheRead, cacheWrite, totalTokens, reasoning, cost);

  static int _asInt(dynamic value) =>
      value is int ? value : int.tryParse(value?.toString() ?? '') ?? 0;
  static double _asDouble(dynamic value) => value is num
      ? value.toDouble()
      : double.tryParse(value?.toString() ?? '') ?? 0;
}

/// Session-wide totals from the backend's `get_session_stats` command.
class PiSessionStats {
  final PiUsage tokens;
  final double cost;

  /// Current context-window usage, which Pi omits right after compaction.
  final int? contextTokens;
  final int? contextWindow;
  final double? contextPercent;

  const PiSessionStats({
    required this.tokens,
    this.cost = 0,
    this.contextTokens,
    this.contextWindow,
    this.contextPercent,
  });

  factory PiSessionStats.fromJson(Map<String, dynamic> json) {
    final context = json['contextUsage'];
    return PiSessionStats(
      tokens: PiUsage.fromJson(json['tokens']),
      cost: json['cost'] is num ? (json['cost'] as num).toDouble() : 0,
      contextTokens: context is Map ? PiUsage._asInt(context['tokens']) : null,
      contextWindow:
          context is Map ? PiUsage._asInt(context['contextWindow']) : null,
      contextPercent:
          context is Map ? PiUsage._asDouble(context['percent']) : null,
    );
  }
}

/// Pi's own record that it summarised the conversation it just replaced.
///
/// Only the live event is modelled, on purpose. Pi's stored `compaction` entry
/// carries the same summary but no reason and no figure for what is left after,
/// and RPC `get_messages` - the only history command the app has - does not
/// return it at all, so a resumed conversation still shows nothing about its own
/// compactions. Closing that gap means `get_entries`; it is not a reason to
/// render the live event from a shape the app never receives.
class PiCompaction {
  /// Why Pi compacted: `manual` (a `/compact`), `threshold` (the conversation
  /// crossed Pi's auto-compaction threshold) or `overflow` (the provider refused
  /// the request, or a response stopped at the length limit).
  ///
  /// A string rather than an enum: Pi can add a reason, and one the app has
  /// never seen still has to be shown instead of dropped.
  final String reason;

  /// The context it replaced, and Pi's estimate of what is left after it.
  ///
  /// `estimatedTokensAfter` is newer than `tokensBefore`, so either one can be
  /// absent - and a card that invented the missing half would be reporting a
  /// number nobody measured.
  final int? tokensBefore;
  final int? tokensAfter;

  /// What Pi now remembers, in its own words. This is the whole content of a
  /// successful compaction, and the reason it lives here rather than in a
  /// message's `content`: it is not something Pi said *in* the conversation, it
  /// is what replaced part of it.
  final String summary;

  /// Why it did not happen, when it did not. `aborted` is someone stopping it;
  /// [errorMessage] is the summarisation itself failing. Both are worth a line
  /// in the chat: the user watched the pause, and a pause that freed nothing is
  /// the thing they would otherwise have to guess at.
  final String? errorMessage;
  final bool aborted;

  const PiCompaction({
    required this.reason,
    this.tokensBefore,
    this.tokensAfter,
    this.summary = '',
    this.errorMessage,
    this.aborted = false,
  });

  /// A compaction that produced no summary did not compact anything, and the
  /// chat says so rather than showing an empty block.
  bool get failed => summary.isEmpty;

  factory PiCompaction.fromEvent(Map<String, dynamic> event) {
    final result = event['result'] is Map<String, dynamic>
        ? event['result'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return PiCompaction(
      reason: event['reason'] as String? ?? '',
      tokensBefore: _asInt(result['tokensBefore']),
      tokensAfter: _asInt(result['estimatedTokensAfter']),
      summary: result['summary'] as String? ?? '',
      errorMessage: event['errorMessage'] as String?,
      aborted: event['aborted'] == true,
    );
  }

  static int? _asInt(dynamic value) =>
      value is num ? value.round() : (value is String ? int.tryParse(value) : null);
}

class PiMessage {
  final String id;
  final String role; // 'user' or 'assistant'
  String content;
  final DateTime timestamp;
  final List<PiTool> toolCalls;

  /// Provider-reported usage of a finished assistant response. Null while
  /// streaming, and for tool results (Pi reports none there).
  PiUsage? usage;

  /// Why Pi ended this response, as the provider reported it: `stop`, `error`,
  /// `length`, `aborted`… Null while it is still streaming.
  String? stopReason;

  /// The provider's own description of a failed response - a model the account
  /// cannot use, an expired login, a context window full. Without it the app
  /// shows a failed run as silence: the assistant message exists, has no text,
  /// and a model that never answers looks like a model that is not answering.
  String? errorMessage;

  /// True while Pi is still streaming this reply.
  bool streaming;

  /// Images carried with this message.
  ///
  /// For a message the app sent, they are the ones the user picked, so the
  /// thumbnail stays next to the text the model saw. For a resumed session they
  /// come out of Pi's own transcript, which stores the image inline.
  final List<PiImage> images;

  /// Pi summarised the conversation here.
  ///
  /// A structural event in the transcript, not a turn in it: Pi replaced part of
  /// the conversation with a summary of it. It is carried on a message because
  /// the chat is a transcript in append order, and that is where it belongs -
  /// between the turn that filled the window and the turn that carried on with
  /// less in it. Its `role` is `system` for the same reason: a tool call that
  /// arrives after it must not find its way onto a card that is not a reply.
  final PiCompaction? compaction;

  /// A line the app wrote itself, not something Pi said.
  ///
  /// Used for the one case Pi's own output cannot express: a run that ended
  /// having produced no reply at all. Rendered as a muted status line instead of
  /// a reply bubble, so it never reads as a message from the model. It lives
  /// only in this view - resuming the session reloads Pi's transcript and the
  /// note is gone, which is correct for a status line.
  bool localNote;

  PiMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.timestamp,
    List<PiTool>? toolCalls,
    this.usage,
    this.stopReason,
    this.errorMessage,
    this.streaming = false,
    this.localNote = false,
    this.compaction,
    List<PiImage>? images,
  })  : toolCalls = toolCalls ?? [],
        images = images ?? [];

  factory PiMessage.fromJson(Map<String, dynamic> json) {
    // Pi serialises message content as a list of blocks; join the text ones.
    final rawContent = json['content'];
    String text;
    if (rawContent is List) {
      text = rawContent
          .whereType<Map<String, dynamic>>()
          .where((block) => block['type'] == 'text')
          .map((block) => block['text'] as String? ?? '')
          .join();
    } else {
      text = rawContent as String? ?? '';
    }

    return PiMessage(
      id: json['id'] as String? ?? '',
      role: json['role'] as String? ?? 'user',
      content: text,
      images: rawContent is List
          ? (rawContent
              .map(PiImage.fromContentBlock)
              .whereType<PiImage>()
              .toList())
          : const [],
      timestamp: json['timestamp'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['timestamp'] as int)
          : DateTime.now(),
      toolCalls: (json['toolCalls'] as List<dynamic>?)
          ?.map((e) => PiTool.fromJson(e as Map<String, dynamic>))
          .toList(),
      usage: json['usage'] == null ? null : PiUsage.fromJson(json['usage']),
      stopReason: json['stopReason'] as String?,
      errorMessage: json['errorMessage'] as String?,
    );
  }

  /// What the copy button puts on the clipboard: the reply text, or - for a
  /// bubble that is only tool calls - the calls and their results, which is the
  /// text that bubble actually shows.
  String get copyableText {
    // A compaction's text is the summary, which is exactly the thing you might
    // want to paste somewhere else. The token figures in its header are a
    // measurement of what was dropped, not content.
    if (compaction != null) {
      final c = compaction!;
      if (c.summary.isNotEmpty) return c.summary;
      return c.errorMessage ?? (c.aborted ? 'Compaction stopped.' : '');
    }
    if (content.isNotEmpty) return content;
    if (toolCalls.isEmpty) return '';
    return toolCalls.map((tool) => tool.toPlainText()).join('\n\n');
  }
}

class PiTool {
  final String id;
  final String name;
  final Map<String, dynamic> arguments;
  String? result;

  /// Pi's own verdict on the call. Only meaningful once there is a [result].
  bool isError;

  /// The images the tool returned.
  ///
  /// A tool result's content is text *and* image blocks, and until now the app
  /// read only the text half. That is the whole of what an agent's picture is
  /// made of: a `codemode` script calling `image()`, a `read` of a photo, an MCP
  /// tool that returns a screenshot. The text half - which is what the model is
  /// actually shown - names the file the image was saved to; the image itself is
  /// the thing the user asked for, and it was being dropped.
  final List<PiImage> images;

  PiTool({
    required this.name,
    required this.arguments,
    this.id = '',
    this.result,
    this.isError = false,
    List<PiImage>? images,
  }) : images = images ?? [];

  factory PiTool.fromJson(Map<String, dynamic> json) {
    return PiTool(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      arguments: json['arguments'] as Map<String, dynamic>? ?? {},
      result: json['result'] as String?,
    );
  }

  /// The call as plain text, for copying a bubble that is only tool calls:
  /// `bash(command: ls)` followed by what it printed.
  String toPlainText() {
    final args = arguments.entries
        .map((entry) => '${entry.key}: ${entry.value}')
        .join(', ');
    final header = args.isEmpty ? name : '$name($args)';
    final body = result ?? '';
    return body.isEmpty ? header : '$header\n$body';
  }
}

class PiModel {
  final String id;
  final String name;
  final String provider;
  final bool available;

  /// What this model accepts, exactly as Pi reports it: `["text", "image"]`.
  ///
  /// Pi sends this on every model it offers, so "can this model take a photo?"
  /// is answered by the model list rather than guessed from the model's name.
  final List<String> input;

  bool get acceptsImages => input.contains('image');

  PiModel({
    required this.id,
    required this.name,
    required this.provider,
    this.available = true,
    this.input = const [],
  });

  factory PiModel.fromJson(Map<String, dynamic> json) {
    return PiModel(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      provider: json['provider'] as String? ?? '',
      available: json['available'] as bool? ?? true,
      input: switch (json['input']) {
        final List list => list.map((entry) => entry.toString()).toList(),
        _ => const [],
      },
    );
  }
}

/// An image the app carries into a prompt, or reads back out of a transcript.
///
/// `base64Data` is the payload Pi's RPC expects (no `data:` prefix); `bytes`
/// is the size of those decoded bytes, which is what the model is actually
/// charged for and what the app shows on the attachment chip.
class PiImage {
  final String name;
  final String mimeType;
  final String base64Data;
  final int width;
  final int height;

  PiImage({
    required this.name,
    required this.mimeType,
    required this.base64Data,
    this.width = 0,
    this.height = 0,
  });

  int get bytes => (base64Data.length * 3) ~/ 4;

  String get sizeLabel {
    const kb = 1024;
    if (bytes < kb) return '$bytes B';
    if (bytes < 1024 * kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '${(bytes / kb / kb).toStringAsFixed(1)} MB';
  }

  /// The shape Pi's `prompt` command takes for one image.
  Map<String, dynamic> toJson() => {
        'type': 'image',
        'data': base64Data,
        'mimeType': mimeType,
      };

  /// An image block from Pi's own transcript (`ImageContent`).
  ///
  /// [name] is what a placeholder says when the bytes will not draw. A transcript
  /// image has no name of its own, so a caller that knows which one it is (a
  /// tool result carrying three of them) passes one; the ones a user sent are
  /// already named by the picker.
  static PiImage? fromContentBlock(dynamic block, {String? name}) {
    if (block is! Map) return null;
    if (block['type'] != 'image') return null;
    final data = block['data'];
    final mimeType = block['mimeType'];
    if (data is! String || data.isEmpty || mimeType is! String) return null;
    return PiImage(
      name: name ?? 'image',
      mimeType: mimeType,
      base64Data: data,
    );
  }
}

class PiSessionInfo {
  final String path;
  final String id;
  final String cwd;
  final String? name;
  final String preview;
  final int messageCount;
  final DateTime modified;

  PiSessionInfo({
    required this.path,
    required this.id,
    required this.cwd,
    required this.preview,
    required this.messageCount,
    required this.modified,
    this.name,
  });

  factory PiSessionInfo.fromJson(Map<String, dynamic> json) {
    return PiSessionInfo(
      path: json['path'] as String? ?? '',
      id: json['id'] as String? ?? '',
      cwd: json['cwd'] as String? ?? '',
      name: json['name'] as String?,
      preview: json['preview'] as String? ?? '',
      messageCount: json['messageCount'] as int? ?? 0,
      modified: DateTime.tryParse(json['modified'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class DirEntry {
  final String name;
  final String path;
  final bool? isDirectory;
  final int? size;

  DirEntry({
    required this.name,
    required this.path,
    this.isDirectory,
    this.size,
  });

  factory DirEntry.fromJson(Map<String, dynamic> json) {
    return DirEntry(
      name: json['name'] as String? ?? '',
      path: json['path'] as String? ?? '',
      isDirectory: json['isDirectory'] as bool?,
      size: json['size'] as int?,
    );
  }
}

class FileListing {
  final String path;
  final String? parent;
  final List<DirEntry> roots;
  final List<DirEntry> entries;
  final String? current;

  /// [current] shortened to "~" / "~/..." for display.
  final String? cwdDisplay;
  final List<String> recent;

  FileListing({
    required this.path,
    this.parent,
    required this.roots,
    required this.entries,
    this.current,
    this.cwdDisplay,
    required this.recent,
  });

  factory FileListing.fromJson(Map<String, dynamic> json) {
    return FileListing(
      path: json['path'] as String? ?? '',
      parent: json['parent'] as String?,
      roots: (json['roots'] as List<dynamic>? ?? [])
          .map((e) => DirEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      entries: (json['entries'] as List<dynamic>? ?? [])
          .map((e) => DirEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      current: json['current'] as String?,
      cwdDisplay: json['cwdDisplay'] as String?,
      recent: (json['recent'] as List<dynamic>? ?? [])
          .map((e) => e as String)
          .toList(),
    );
  }
}

/// One of the user's GitHub repositories, as the clone picker lists them.
///
/// [slug] is `owner/name`, which is what a clone is asked for; [name] is the
/// directory it will land in, which is the thing the file browser then shows.
class GitHubRepo {
  final String slug;
  final String name;
  final String owner;
  final String url;
  final bool isPrivate;
  final String? description;

  /// When it was last pushed to. The backend lists most recent first, so this
  /// is only ever shown — the order is already decided.
  final DateTime? pushedAt;

  GitHubRepo({
    required this.slug,
    required this.name,
    required this.owner,
    required this.url,
    this.isPrivate = false,
    this.description,
    this.pushedAt,
  });

  factory GitHubRepo.fromJson(Map<String, dynamic> json) {
    final pushed = json['pushedAt'] as String?;
    return GitHubRepo(
      slug: json['slug'] as String? ?? '',
      name: json['name'] as String? ?? '',
      owner: json['owner'] as String? ?? '',
      url: json['url'] as String? ?? '',
      isPrivate: json['isPrivate'] == true,
      description: json['description'] as String?,
      pushedAt: pushed == null ? null : DateTime.tryParse(pushed),
    );
  }
}

class FileContent {
  final String content;
  final int size;
  final bool isText;
  final String encoding;

  /// Set when the backend recognised the file's bytes as an image: the MIME type
  /// it read them as, and the bytes themselves.
  ///
  /// The image arrives as base64 rather than as a URL because that is the shape
  /// every other image in this app already travels in - an attachment, an image
  /// in a tool result, a stored one in a session file - so drawing a file the
  /// agent made uses the one thing the app already knows how to draw instead of
  /// opening a second way for bytes to get here.
  final String? mimeType;
  final String? base64Data;

  FileContent({
    required this.content,
    required this.size,
    required this.isText,
    required this.encoding,
    this.mimeType,
    this.base64Data,
  });

  /// An image the app can draw, rather than a file whose bytes are text.
  bool get isImage => base64Data != null && base64Data!.isNotEmpty;

  /// The name the viewer labels a picture with: `PNG`, from the MIME type the
  /// backend read off the bytes. Null when there is nothing to name.
  String? get imageFormatLabel {
    if (!isImage || mimeType == null) return null;
    final subtype = mimeType!.split('/').last.toUpperCase();
    return subtype.isEmpty ? null : subtype;
  }

  factory FileContent.fromJson(Map<String, dynamic> json) {
    return FileContent(
      content: json['content'] as String? ?? '',
      size: json['size'] as int? ?? 0,
      isText: json['isText'] as bool? ?? true,
      encoding: json['encoding'] as String? ?? 'utf-8',
      mimeType: json['mimeType'] as String?,
      base64Data: json['base64Data'] as String?,
    );
  }
}

class DirListing {
  final String path;
  final String? parent;
  final List<DirEntry> roots;
  final List<DirEntry> entries;
  final String? current;

  /// [current] shortened to "~" / "~/..." for display.
  final String? cwdDisplay;
  final List<String> recent;

  DirListing({
    required this.path,
    this.parent,
    required this.roots,
    required this.entries,
    this.current,
    this.cwdDisplay,
    required this.recent,
  });

  factory DirListing.fromJson(Map<String, dynamic> json) {
    return DirListing(
      path: json['path'] as String? ?? '',
      parent: json['parent'] as String?,
      roots: (json['roots'] as List<dynamic>? ?? [])
          .map((e) => DirEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      entries: (json['entries'] as List<dynamic>? ?? [])
          .map((e) => DirEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      current: json['current'] as String?,
      cwdDisplay: json['cwdDisplay'] as String?,
      recent: (json['recent'] as List<dynamic>? ?? [])
          .map((e) => e as String)
          .toList(),
    );
  }
}

class PiEvent {
  final String type;
  final Map<String, dynamic> data;
  final DateTime timestamp;

  PiEvent({
    required this.type,
    required this.data,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  factory PiEvent.fromJson(Map<String, dynamic> json) {
    // The backend wraps Pi's records as { type: "pi_event", event: {...} }.
    // Expose the inner record so consumers switch on the real event type.
    final inner = json['event'] as Map<String, dynamic>? ?? json;
    return PiEvent(
      type: inner['type'] as String? ?? '',
      data: inner,
      timestamp: DateTime.now(),
    );
  }
}
