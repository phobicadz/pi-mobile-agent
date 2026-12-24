import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import '../services/pi_service.dart';
import '../utils/tool_step.dart';
import '../models/pi_models.dart';
import '../models/turn_progress.dart';
import '../utils/image_attachment.dart' show maxImagesPerPrompt, preparePickedImage, ImageAttachmentError;
import '../utils/image_picking.dart';

class PiViewModel extends ChangeNotifier {
  final PiService piService;

  PiState? _state;
  final List<PiMessage> _messages = [];
  List<PiModel> _availableModels = [];
  List<PiSessionInfo> _sessions = [];
  String? _workingDirectory;
  String? _workingDirectoryDisplay;
  String? _gitBranch;
  GitStatus? _gitStatus;
  String? _sessionName;
  String? _liveSessionPath;
  bool _refreshingSessions = false;
  final List<PiTool> _trimmedEdits = [];
  bool _loadingDirectories = false;
  bool _isLoading = false;
  bool _loadingSessions = false;

  /// Whether a finished run announces itself.
  ///
  /// Mirrored from the backend, which owns it — see `PiService.notificationUpdates`.
  /// It starts at the app's own default rather than nothing, because the switch
  /// has to render before the first reply arrives and "off" is not a state worth
  /// guessing at.
  bool _notificationsEnabled = true;

  /// A saved conversation is being loaded back into the live Pi session.
  ///
  /// Kept apart from [_isLoading] because the two need saying differently: the
  /// chat shows "restoring session" for this one, and the app must not put a
  /// running-turn status line over a chat that is only being read off disk.
  /// [_isLoading] is still set as well, because every action that would start a
  /// new turn has to be closed while the old one is being restored.
  bool _resumingSession = false;

  /// A session path from `?session=<path>` in the page URL.
  ///
  /// Set when the app is opened from a Pi completion notification link. Held
  /// until the backend is known reachable, then cleared before use so a reload
  /// or a second frame does not resume the same conversation again.
  String? _pendingSessionLink =
      kIsWeb ? Uri.base.queryParameters['session'] : null;

  String? _error;
  String _userInput = '';

  /// Images held for the next prompt.
  ///
  /// They live here rather than going straight out: picking an image on a phone
  /// is often accidental, and the user has to be able to see what is about to
  /// be sent and take it back out before it is.
  final List<PiImage> _attachments = [];

  /// Where this view gets images from. Swapped in tests, which have no browser
  /// and therefore no file picker to open.
  Future<List<PickedImage>> Function() _pickImages = pickImagesFromDevice;
  bool _devicePickerAvailable = deviceImagePickerSupported;

  /// The assistant reply currently being streamed, if any.
  PiMessage? _streamingMessage;

  /// A turn is running but Pi has put nothing on screen yet (no assistant
  /// message has started). The chat shows a "thinking" bubble for exactly this
  /// window, which is otherwise an unresponsive-looking chat.
  bool _awaitingModel = false;

  // --- live progress for the current run ---------------------------------
  //
  // Pi reports token usage in two places: on every `message_update` frame
  // (`usage`, cumulative for the response being streamed) and on the finished
  // assistant message (`message.usage`). A run answers once per tool round, so
  // the per-response numbers are summed for the run total.

  /// Usage of the assistant response currently streaming.
  PiUsage _liveUsage = PiUsage.zero;

  /// Usage of the responses already completed in this run.
  PiUsage _runUsage = PiUsage.zero;

  /// Milliseconds the model spent generating the responses already completed in
  /// this run - Pi's own per-response `durationMs` where it reported one.
  int _runModelMs = 0;

  /// Clock for the response currently in flight, started when that response
  /// begins. A finished response reports its own duration; a streaming one has
  /// nothing else to measure against.
  Stopwatch? _responseClock;

  /// Characters streamed for the response in flight. Providers that report
  /// usage only at completion would otherwise show nothing while working.
  int _responseChars = 0;

  /// Characters of tool output produced in this run - how far a file read or a
  /// long command has got - which is the progress the user asked to see when Pi
  /// is reading or writing a file.
  int _toolOutputChars = 0;
  final Map<String, int> _toolOutputByCall = {};

  /// Status-line label and icon per tool call, so a `tool_execution_update`
  /// that omits the arguments does not downgrade `read index.ts` to `read`.
  final Map<String, (String, ActivityKind)> _toolLabels = {};

  /// What the status line shows: the icon kind and its label.
  ActivityKind _activityKind = ActivityKind.idle;
  String _activity = '';

  PiSessionStats? _sessionStats;

  /// Bumped whenever the rendered message list changes. The chat list listens
  /// to this instead of the whole view model, so unrelated updates (state
  /// polling, session browsing) cannot make it rebuild.
  int _messagesVersion = 0;

  bool _disposed = false;
  bool _notifyScheduled = false;
  DateTime _lastNotifyAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Pi streams text token by token. Re-rendering the chat for every token is
  /// what makes streaming look janky, so updates are coalesced to this
  /// interval; the visible result is the same, at a fraction of the work.
  static const Duration _streamNotifyInterval = Duration(milliseconds: 60);

  PiViewModel({required this.piService}) {
    _initialize();
  }

  // Getters
  PiState? get state => _state;
  List<PiMessage> get messages => _messages;

  /// Every call in this conversation that edits a file, oldest first -
  /// including the ones whose message the chat has since dropped.
  Iterable<PiTool> get editCalls => _trimmedEdits.followedBy(
      _messages.expand((m) => m.toolCalls).where(isEditTool));

  List<PiModel> get availableModels => _availableModels;
  List<PiSessionInfo> get sessions => _sessions;
  String? get workingDirectory => _workingDirectory;

  /// Same directory, shortened to "~" / "~/..." for the app bar.
  String? get workingDirectoryDisplay =>
      _workingDirectoryDisplay ?? _workingDirectory;
  String? get gitBranch => _gitBranch;

  /// Branch name plus working-tree counts, for the app bar tooltip.
  GitStatus? get gitStatus => _gitStatus;

  /// The name of the conversation the live Pi is in, or null when it has none.
  ///
  /// Only Pi can say this: the live session is the one its process is holding,
  /// and a name is whatever the last `session_info` in that file said. It is
  /// refreshed with the rest of the state, so renaming the live session shows up
  /// in the bar as soon as the state is asked for again.
  String? get sessionName => _sessionName;

  /// The file the live Pi session is backed by, or null when it has none (a
  /// conversation with no turns yet has no file).
  ///
  /// The session picker needs it for one decision: which row is the conversation
  /// being had, and therefore must not be deleted out from under the agent that
  /// is still writing it.
  String? get liveSessionPath => _liveSessionPath;
  bool get loadingDirectories => _loadingDirectories;
  bool get loadingSessions => _loadingSessions;

  /// What the notice switch is currently set to, as the backend said it.
  bool get notificationsEnabled => _notificationsEnabled;
  bool get isLoading => _isLoading;
  bool get resumingSession => _resumingSession;
  String? get error => _error;
  String get userInput => _userInput;
  int get messagesVersion => _messagesVersion;
  bool get awaitingModel => _awaitingModel;

  /// Images waiting to be sent with the next prompt.
  List<PiImage> get attachments => List.unmodifiable(_attachments);
  int get attachmentLimit => maxImagesPerPrompt;

  /// The model Pi is answering with, when it is one Pi offered.
  ///
  /// Null when the current model is one Pi was started with but does not offer,
  /// or before any state has arrived.
  PiModel? get currentModel {
    final id = _state?.currentModel;
    if (id == null) return null;
    final provider = _state?.currentModelProvider;
    for (final candidate in _availableModels) {
      if (candidate.id == id &&
          (provider == null || candidate.provider == provider)) {
        return candidate;
      }
    }
    return null;
  }

  /// Whether the current model can be sent an image.
  ///
  /// Unknown is treated as yes: refusing to attach a photo because the app could
  /// not match the running model against the list Pi offered would hide the
  /// feature for a model that can in fact see it, and the provider says so in
  /// the reply if it cannot.
  bool get attachmentsAccepted => currentModel?.acceptsImages ?? true;

  /// Whether this build can open the device's picker at all.
  bool get deviceImagePickerAvailable => _devicePickerAvailable;

  /// Whether the attach control should be offered at all.
  bool get canAttachImages => _devicePickerAvailable && attachmentsAccepted;

  /// Why it is not offered, in the words the app shows.
  String? get attachmentUnavailableReason {
    if (!_devicePickerAvailable) return 'This app build cannot open the device’s file picker.';
    if (!attachmentsAccepted) {
      final name = _state?.currentModel ?? 'the current model';
      return '$name does not accept images. Switch to one that can.';
    }
    return null;
  }

  /// Live view of the run in flight, shown in the streaming chat bubble.
  TurnProgress get progress {
    final waiting = _activity.isEmpty && _awaitingModel;
    return TurnProgress(
      active: _isLoading,
      kind: waiting ? ActivityKind.waiting : _activityKind,
      activity: _activity.isNotEmpty
          ? _activity
          : (waiting ? 'waiting for model' : ''),
      completed: _runUsage,
      live: _liveUsage,
      estimatedTokens: _responseChars ~/ 4,
      toolOutputChars: _toolOutputChars,
      contextTokens: _sessionStats?.contextTokens,
      contextWindow: _sessionStats?.contextWindow,
      contextPercent: _sessionStats?.contextPercent,
      modelSeconds: _modelSeconds(),
    );
  }

  /// Seconds the model has spent generating in this run, including the response
  /// still in flight. Tool time is not in it - see [TurnProgress.modelSeconds].
  double _modelSeconds() {
    final liveMs = _responseClock?.isRunning == true
        ? _responseClock!.elapsed.inMilliseconds
        : 0;
    return (_runModelMs + liveMs) / 1000.0;
  }

  PiSessionStats? get sessionStats => _sessionStats;
  bool get isConnected => piService.isConnected;

  void _initialize() {
    // Subscribe to Pi service events
    piService.events.listen(_handleEvent);

    // The backend pushes this on connect and after any device moves the switch,
    // so a phone and a laptop cannot end up showing two settings of one switch.
    piService.notificationUpdates.listen((enabled) {
      if (_disposed || _notificationsEnabled == enabled) return;
      _notificationsEnabled = enabled;
      notifyListeners();
    });

    piService.stateUpdates.listen((state) {
      _state = state;
      // The backend reports Pi's working directory in every state update, so the
      // app bar shows the real directory from the first connect instead of a
      // placeholder until something has been browsed.
      if (state.cwd != null && state.cwd!.isNotEmpty) {
        _workingDirectory = state.cwd;
        _workingDirectoryDisplay = state.cwdDisplay ?? state.cwd;
      }
      // Capture git branch for display in the app bar
      _gitBranch = state.gitBranch;
      _gitStatus = state.gitStatus;
      // Assigned rather than kept when absent, because Pi omits sessionName when
      // the session has no name - and a bar still showing the old name after a
      // rename to nothing, or after a new session, is describing a session it is
      // no longer in.
      _sessionName = state.sessionName;
      _liveSessionPath = state.sessionFile;
      // Pi's state is the only thing that can say whether a run is still in
      // flight after the socket dropped mid-run - a backend restart, a phone
      // sleeping, a walk out of wifi range. The agent_end that would have
      // cleared it never arrives, and without this the send, stop and new-session
      // buttons stay disabled for the rest of the session.
      if (!state.isProcessing && _isLoading) {
        _isLoading = false;
        _awaitingModel = false;
        _streamingMessage?.streaming = false;
        _streamingMessage = null;
        _bumpMessages();
        _setActivity(ActivityKind.idle, '');
      }

      // A notification deep link has to wait for this first state update: it is
      // the only proof the socket is open, and resume_session over a closed one
      // would fail before the app ever had a chance to retry.
      final deepLink = _pendingSessionLink;
      if (deepLink != null) {
        _pendingSessionLink = null;
        unawaited(resumeSession(deepLink));
      }

      // The first state fetch can beat the initial model load (the socket may
      // not be open yet), so retry once we know the backend is reachable.
      if (_availableModels.isEmpty) {
        unawaited(_loadModels());
      }
      // The same reasoning covers the context meter: it renders nothing until Pi
      // has measured a figure, and nothing asks for that measurement on connect.
      // Keying on "unmeasured" rather than "first update" is what makes a
      // reconnect, and a session switch that dropped the old numbers, ask for it
      // too instead of leaving the bar blank until the next run happens to end.
      if (_sessionStats == null) {
        unawaited(_refreshSessionStats());
      }
      // And the same goes for the conversation itself. Reopening the app after
      // closing it starts nothing: the backend's Pi process has been alive the
      // whole time, in its own directory, with its own history and its own token
      // totals - and the state above tells the app bar all three. Loading what
      // that session actually contains is what makes the chat agree with the bar
      // instead of showing an empty one beside another conversation's numbers.
      //
      // Not while a run is in flight: Pi is mid-answer, the chat is being built
      // from the live event stream, and swapping in the messages persisted so far
      // would drop the reply arriving right now.
      if (_messages.isEmpty &&
          !state.isProcessing &&
          !_resumingSession &&
          !_historyHydrating) {
        unawaited(_hydrateCurrentSession());
      }
      _notifyNow();
    });

    // Load initial data
    _loadModels();
  }

  /// Keeps the prompt in the model so it can be submitted from anywhere. The
  /// text itself is rendered by the app's own TextField, so this deliberately
  /// does not notify: notifying here rebuilt the whole chat on every keystroke.
  void setUserInput(String input) {
    _userInput = input;
  }

  /// Move the notice switch.
  ///
  /// Applied locally as well as sent: a switch that only changes when the answer
  /// comes back is a switch that appears not to have been pressed, on a LAN that
  /// can be slow or asleep. The backend's own value arrives on
  /// `notificationUpdates` either way and is what the switch settles on.
  Future<void> setNotificationsEnabled(bool enabled) async {
    if (_notificationsEnabled != enabled) {
      _notificationsEnabled = enabled;
      _notifyNow();
    }
    await piService.setNotifications(enabled);
  }

  void _notifyNow() {
    if (_disposed) return;
    _lastNotifyAt = DateTime.now();
    notifyListeners();
  }

  /// Coalesces Pi's high-frequency events into one rebuild per interval.
  void _scheduleNotify() {
    if (_notifyScheduled || _disposed) return;
    _notifyScheduled = true;
    final wait =
        _streamNotifyInterval - DateTime.now().difference(_lastNotifyAt);
    Future<void>.delayed(wait < Duration.zero ? Duration.zero : wait, () {
      _notifyScheduled = false;
      if (_disposed) return;
      _lastNotifyAt = DateTime.now();
      notifyListeners();
    });
  }

  void _bumpMessages() => _messagesVersion++;

  Future<void> _loadModels() async {
    try {
      _availableModels = await piService.getAvailableModels();
      _notifyNow();
    } catch (e) {
      _error = 'Failed to load models: $e';
      _notifyNow();
    }
  }

  void _handleEvent(PiEvent event) {
    final data = event.data;

    switch (event.type) {
      case 'agent_start':
        _resetRunCounters();
        _isLoading = true;
        break;

      case 'turn_start':
        _awaitingModel = true;
        _setActivity(ActivityKind.waiting, 'waiting for model');
        break;

      case 'message_start':
        final message = data['message'];
        if (message is Map<String, dynamic>) {
          if (message['role'] == 'assistant') {
            _awaitingModel = false;
            // Each assistant response starts a fresh usage count; the run total
            // is kept separately in [_runUsage].
            _liveUsage = PiUsage.zero;
            _responseChars = 0;
            // Generation has started: this is the window a rate is measured over.
            _responseClock?.stop();
            _responseClock = Stopwatch()..start();
            _setActivity(ActivityKind.thinking, 'thinking');
          }
          _addMessage(PiMessage.fromJson(message),
              streaming: message['role'] == 'assistant');
        }
        break;

      case 'message_update':
        _handleMessageUpdate(data);
        break;

      case 'message_end':
        final message = data['message'];
        if (message is Map<String, dynamic>) {
          // The completed message is the authoritative source of its usage, and
          // of why it ended: a provider that refused the request says so here,
          // and that reason is the only content the response has.
          final parsed = PiMessage.fromJson(message);
          final usage = parsed.usage ?? PiUsage.zero;
          if (!usage.isEmpty) {
            _runUsage = _runUsage + usage;
            _liveUsage = PiUsage.zero;
            _responseChars = 0;
          }
          final text = _textOf(message);
          // Pi times every response it streamed, and that is the honest
          // denominator for a generation rate. Where it reported none, the clock
          // started when this response began stands in for it.
          final reportedMs = message['durationMs'];
          if (reportedMs is int && reportedMs > 0) {
            _runModelMs += reportedMs;
          } else if (_responseClock != null && _responseClock!.isRunning) {
            _runModelMs += _responseClock!.elapsed.inMilliseconds;
          }
          _responseClock?.stop();
          _responseClock = null;
          if (_streamingMessage != null) {
            if (text.isNotEmpty) _streamingMessage!.content = text;
            // The bubble Pi just finished writing carries its own usage, so the
            // reply shows what it cost.
            if (!usage.isEmpty) _streamingMessage!.usage = usage;
            _streamingMessage!.stopReason = parsed.stopReason;
            _streamingMessage!.errorMessage = parsed.errorMessage;
            _streamingMessage!.streaming = false;
            _streamingMessage = null;
            // The bubble Pi finished writing must stop showing the live status
            // line, so the chat list has to rebuild it.
            _bumpMessages();
          } else {
            if (parsed.content.isNotEmpty ||
                parsed.toolCalls.isNotEmpty ||
                parsed.errorMessage != null) {
              _addMessage(parsed);
            }
          }
        }
        break;

      case 'tool_execution_start':
        final args = _argsOf(data['args']);
        final toolId = data['toolCallId'] as String? ?? '';
        final toolName = data['toolName'] as String? ?? 'tool';
        final label = _describeTool(toolName, args);
        final kind = activityForTool(toolName);
        _toolLabels[toolId] = (label, kind);
        _setActivity(kind, label);
        _appendTool(PiTool(
          id: toolId,
          name: data['toolName'] as String? ?? 'tool',
          arguments: args,
        ));
        break;

      case 'tool_execution_update':
        _trackToolOutput(
          data['toolCallId'] as String?,
          data['partialResult'],
          data['toolName'] as String?,
          _argsOf(data['args']),
        );
        break;

      case 'tool_execution_end':
        _trackToolOutput(
          data['toolCallId'] as String?,
          data['result'],
          null,
          const {},
        );
        // The final frame is the one that carries the result's image blocks, so
        // it is the one the images are read from. A partial result is a progress
        // report - the byte count behind "Pi is working" - and taking content
        // from it would mean an image could be shown from a half-written result
        // and then replaced by the finished one.
        _finishTool(
          data['toolCallId'] as String?,
          _resultText(data['result']),
          images: _imagesOfResult(data['result']),
          isError: data['isError'] == true,
        );
        break;

      case 'agent_end':
        _streamingMessage?.streaming = false; // never leave a spinner spinning
        _streamingMessage = null;
        _responseClock?.stop();
        _responseClock = null;
        // Before the chat is rebuilt: a run that produced no reply has to say
        // so, or the turn ends as visible silence.
        _noteEmptyRun(data['messages']);
        _bumpMessages();
        _awaitingModel = false;
        _isLoading = false;
        _liveUsage = PiUsage.zero; // already counted into [_runUsage]
        _setActivity(ActivityKind.idle, '');
        break;

      case 'agent_settled':
        // Pi has no more automatic work: pull the session totals so the next
        // run can show real context usage instead of only this run's numbers.
        _awaitingModel = false;
        _isLoading = false;
        _setActivity(ActivityKind.idle, '');
        unawaited(_refreshSessionStats());
        break;

      case 'compaction_start':
        // A summarisation pass is a model call of its own - the slow kind, with
        // the whole conversation as its input - and it lands between turns, where
        // the chat would otherwise just stop moving. Saying what the pause is is
        // the difference between "it is working" and "it has hung".
        _setActivity(ActivityKind.compacting, 'compacting context');
        break;

      case 'compaction_end':
        _noteCompaction(data);
        break;

      case 'turn_end':
        // One model request and its tool calls are done. Without this the
        // context meter only moves when the whole run settles, which for a run
        // that reads and writes its way through a codebase means the number you
        // act on is as stale as the run is long. agent_settled still does the
        // authoritative one; this is the meter keeping up in between.
        unawaited(_refreshSessionStats());
        return;

      default:
        // Other lifecycle events are not rendered as chat bubbles.
        return;
    }

    _scheduleNotify();
  }

  void _handleMessageUpdate(Map<String, dynamic> data) {
    // Pi attaches the latest cumulative usage of the response being streamed to
    // every frame. It can stay zero until completion, so the character count is
    // kept as a fallback estimate.
    final usage = PiUsage.fromJson(data['usage']);
    if (!usage.isEmpty) _liveUsage = usage;

    final inner = data['assistantMessageEvent'];
    if (inner is! Map<String, dynamic>) return;

    switch (inner['type']) {
      case 'thinking_start':
        _setActivity(ActivityKind.thinking, 'thinking');
        break;

      case 'thinking_delta':
        final delta = inner['delta'] as String? ?? '';
        if (delta.isEmpty) return;
        // Thinking is not rendered as a bubble, but counting it is what makes
        // "Pi is working" visible while it reasons.
        _responseChars += delta.length;
        _setActivity(ActivityKind.thinking, 'thinking');
        break;

      case 'text_start':
        _setActivity(ActivityKind.writing, 'writing');
        break;

      case 'text_delta':
        final delta = inner['delta'] as String? ?? '';
        if (delta.isEmpty) return;
        _responseChars += delta.length;
        _setActivity(ActivityKind.writing, 'writing');
        _ensureStreamingMessage().content += delta;
        _bumpMessages();
        break;

      case 'toolcall_start':
        final toolName = inner['toolName'] as String? ?? 'tool';
        _setActivity(activityForTool(toolName), 'calling $toolName');
        break;

      case 'toolcall_delta':
        _responseChars += (inner['delta'] as String? ?? '').length;
        break;

      case 'toolcall_end':
        final call = inner['toolCall'];
        if (call is Map<String, dynamic>) {
          _appendTool(PiTool(
            id: call['id'] as String? ?? '',
            name: call['name'] as String? ?? 'tool',
            arguments: _argsOf(call['arguments']),
          ));
        }
        break;
    }
  }

  /// Tool arguments, tolerant of any map the frame carries (`const {}`, a
  /// decoded JSON object, or none at all) instead of assuming one exact type.
  static Map<String, dynamic> _argsOf(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.cast<String, dynamic>();
    return const {};
  }

  void _resetRunCounters() {
    _liveUsage = PiUsage.zero;
    _runUsage = PiUsage.zero;
    _runModelMs = 0;
    _responseClock?.stop();
    _responseClock = null;
    _responseChars = 0;
    _toolOutputChars = 0;
    _toolOutputByCall.clear();
    _toolLabels.clear();
    _activity = '';
    _activityKind = ActivityKind.idle;
  }

  void _setActivity(ActivityKind kind, String text) {
    _activityKind = kind;
    _activity = text;
  }

  /// Counts tool output growth per call: `partialResult` is the *latest*
  /// partial result and a tool may replace it rather than extend it, so only
  /// the increase is added.
  void _trackToolOutput(
    String? toolCallId,
    dynamic result,
    String? toolName,
    Map<String, dynamic> args,
  ) {
    final id = toolCallId ?? '';
    final length = _resultText(result).length;
    final previous = _toolOutputByCall[id] ?? 0;
    if (length > previous) {
      _toolOutputByCall[id] = length;
      _toolOutputChars += length - previous;
    }
    if (toolName == null) return;
    final label = _describeTool(toolName, args);
    if (label == toolName && _toolLabels[id] != null) {
      // The update repeated no arguments: keep what the start frame reported.
      _setActivity(_toolLabels[id]!.$2, _toolLabels[id]!.$1);
    } else {
      final kind = activityForTool(toolName);
      _toolLabels[id] = (label, kind);
      _setActivity(kind, label);
    }
  }

  /// `read package.json`, `bash npm test`, `grep formatTokens`.
  ///
  /// Paths are shortened to the file name: the app bar already shows the
  /// working directory, and an absolute path would push the token counters off
  /// a phone-width status line.
  static String _describeTool(String name, Map<String, dynamic> args) {
    const pathKeys = ['path', 'filePath', 'file', 'notebook_path'];
    const textKeys = ['command', 'pattern', 'query'];
    String? target;
    for (final key in pathKeys) {
      final value = args[key];
      if (value is String && value.isNotEmpty) {
        target = value.replaceAll(r'\', '/').split('/').last;
        break;
      }
    }
    if (target == null) {
      for (final key in textKeys) {
        final value = args[key];
        if (value is String && value.isNotEmpty) {
          target = value;
          break;
        }
      }
    }
    var text = target ?? '';
    if (text.length > 48) text = '${text.substring(0, 45)}…';
    return text.isEmpty ? name : '$name $text';
  }

  /// Ask Pi for its own session totals and hand them to the app bar.
  ///
  /// Held to one call at a time: turn_end fires once per model request, and a
  /// run can be many of them, so the same question would otherwise be asked
  /// several times over while an answer is already on its way.
  bool _statsInFlight = false;

  Future<void> _refreshSessionStats() async {
    if (_statsInFlight) return;
    _statsInFlight = true;
    try {
      _sessionStats = await piService.getSessionStats();
      // The app bar's context meter reads these. Without saying so, a number Pi
      // has just measured waits for the next run before it is shown.
      _notifyNow();
    } catch (_) {
      // A backend without get_session_stats simply means the progress line
      // shows this run's numbers only.
    } finally {
      _statsInFlight = false;
    }
  }

  /// Load the conversation the live Pi session is holding.
  ///
  /// This is what makes reopening the app mean what it looks like it means. The
  /// backend's Pi process is not restarted when the last tab closes, so coming
  /// back joins a session that kept running - in its own directory, with its own
  /// history and its own token totals. The app bar is fed from the backend's
  /// state and knows all three; only the chat was left to start empty, which is
  /// the point where "my last folder and my last context are back" turns into
  /// "...but the conversation isn't".
  ///
  /// An empty answer is left alone rather than loaded: a fresh session genuinely
  /// has nothing, and clearing a chat to put nothing back in it is a rebuild for
  /// no visible reason.
  bool _historyHydrating = false;

  Future<void> _hydrateCurrentSession() async {
    if (_historyHydrating) return;
    _historyHydrating = true;
    try {
      final history = await piService.loadCurrentHistory();
      if (history.isEmpty) return;
      _loadHistory(history);
      _notifyNow();
    } catch (_) {
      // A backend without get_messages, or a socket that went away mid-request:
      // an empty chat is the honest fallback, not a half-built one.
    } finally {
      _historyHydrating = false;
    }
  }

  PiMessage _ensureStreamingMessage() {
    if (_streamingMessage != null) return _streamingMessage!;
    _awaitingModel = false; // real content exists now; the bubble shows it
    final message = PiMessage(
      id: 'assistant-${DateTime.now().microsecondsSinceEpoch}',
      role: 'assistant',
      content: '',
      timestamp: DateTime.now(),
      streaming: true,
    );
    _messages.add(message);
    _streamingMessage = message;
    _bumpMessages();
    return message;
  }

  void _addMessage(PiMessage message, {bool streaming = false}) {
    if (message.role == 'assistant') {
      if (streaming) {
        // fromJson leaves this false, and ChatBubble only draws the typing
        // indicator for a streaming message - without this, an assistant reply
        // that has started but has no text yet shows nothing at all.
        message.streaming = true;
        _streamingMessage = message;
      }
      _messages.add(message);
    } else if (message.role == 'user' && message.content.isNotEmpty) {
      // Pi echoes every prompt back as a user message; skip echoes of prompts
      // already shown locally or added by an earlier lifecycle event.
      for (final existing in _messages.reversed) {
        if (existing.role != 'user') break;
        if (existing.content == message.content) return;
      }
      _messages.add(message);
    }
    _bumpMessages();
    _trimMessages();
  }

  void _appendTool(PiTool tool) {
    // Pi reports the same tool call twice (toolcall_end then
    // tool_execution_start); attach it once to the assistant reply.
    for (final message in _messages.reversed) {
      for (final existing in message.toolCalls.reversed) {
        if (tool.id.isNotEmpty && existing.id == tool.id) return;
      }
    }

    final target = _streamingMessage ??
        _messages.lastWhere(
          (m) => m.role == 'assistant',
          orElse: () => _ensureStreamingMessage(),
        );
    target.toolCalls.add(tool);
    _bumpMessages();
  }

  void _finishTool(String? toolCallId, String result,
      {List<PiImage> images = const [], bool isError = false}) {
    for (final message in _messages.reversed) {
      for (final tool in message.toolCalls.reversed) {
        if (toolCallId != null && tool.id == toolCallId) {
          tool.result = result;
          tool.isError = isError;
          tool.images.addAll(images);
          _bumpMessages();
          return;
        }
      }
    }
    // Fall back to the most recent unfinished tool call.
    for (final message in _messages.reversed) {
      for (final tool in message.toolCalls.reversed) {
        if (tool.result == null) {
          tool.result = result;
          tool.isError = isError;
          tool.images.addAll(images);
          _bumpMessages();
          return;
        }
      }
    }
  }

  void _clearMessages() {
    _messages.clear();
    _trimmedEdits.clear();
  }

  void _trimMessages() {
    const maxMessages = 100;
    if (_messages.length > maxMessages) {
      final dropped = _messages.length - maxMessages;
      // Every step of a run is a message, so a long session passes this limit
      // easily. The chat can afford to forget its oldest lines; a list of the
      // files that changed cannot quietly leave some out.
      for (final message in _messages.take(dropped)) {
        _trimmedEdits.addAll(message.toolCalls.where(isEditTool));
      }
      _messages.removeRange(0, dropped);
    }
  }

  /// Say so in the chat when a run ends without any reply text.
  ///
  /// Pi hands the whole run to `agent_end`, which is the only place that can
  /// tell "nothing to show" apart from the two cases that already have their own
  /// rendering: a run the user stopped, and a model that refused and said why.
  /// Repeating those as a bare "no reply" would be worse than the silence it
  /// replaces, so both are left alone here.
  void _noteEmptyRun(dynamic rawMessages) {
    if (rawMessages is! List) return;

    var sawAssistant = false;
    var stopReason = '';

    for (final raw in rawMessages) {
      if (raw is! Map<String, dynamic> || raw['role'] != 'assistant') continue;
      sawAssistant = true;

      final content = raw['content'];
      if (content is String && content.trim().isNotEmpty) return;
      if (content is List) {
        for (final block in content) {
          if (block is! Map<String, dynamic>) continue;
          // Running commands is an answer of its own; a run that did work is
          // not a run that said nothing.
          if (block['type'] == 'toolCall') return;
          if (block['type'] == 'text' &&
              (block['text'] as String? ?? '').trim().isNotEmpty) {
            return;
          }
        }
      }

      // A refusal already renders its own reason on its own bubble.
      if (raw['errorMessage'] is String) return;
      final reason = raw['stopReason'] as String? ?? '';
      if (reason.isNotEmpty) stopReason = reason;
    }

    // Nothing to report about a run that never reached the model.
    if (!sawAssistant) return;
    // Stopping a run is the user's own action, and the partial reply plus the
    // stopped state already carry it.
    if (stopReason == 'aborted') return;

    _messages.add(PiMessage(
      id: 'no-reply-${DateTime.now().microsecondsSinceEpoch}',
      role: 'assistant',
      content: switch (stopReason) {
        'length' => 'Pi finished with no reply: the model ran out of tokens.',
        'error' => 'Pi finished with no reply: the provider returned an error.',
        _ => 'Pi finished with no reply.',
      },
      timestamp: DateTime.now(),
      localNote: true,
    ));
    _trimMessages();
  }

  /// Put a compaction in the transcript where it happened.
  ///
  /// The role is `system`, not `assistant`: this is not a turn of the
  /// conversation, and a tool call that arrives after it looks for the last
  /// *reply* to attach itself to. Giving a compaction an assistant role would
  /// hand the next `bash` to a card that is not a reply at all.
  void _noteCompaction(Map<String, dynamic> data) {
    final compaction = PiCompaction.fromEvent(data);
    _messages.add(PiMessage(
      id: 'compaction-${DateTime.now().microsecondsSinceEpoch}',
      role: 'system',
      content: '',
      timestamp: DateTime.now(),
      compaction: compaction,
    ));
    _bumpMessages();
    _trimMessages();
  }

  static String _textOf(Map<String, dynamic> message) {
    final content = message['content'];
    if (content is List) {
      return content
          .whereType<Map<String, dynamic>>()
          .where((block) => block['type'] == 'text')
          .map((block) => block['text'] as String? ?? '')
          .join();
    }
    return content as String? ?? '';
  }

  /// The images a stored message carries.
  ///
  /// Pi keeps an attached image inside the user message it stored, base64 and
  /// all, so a resumed session shows the same photos the user sent rather than
  /// the text half of them.
  static List<PiImage> _imagesOf(Map<String, dynamic> message) {
    final content = message['content'];
    if (content is! List) return const [];
    return content.map(PiImage.fromContentBlock).whereType<PiImage>().toList();
  }

  /// The content blocks of a tool result, in either shape Pi sends one in.
  ///
  /// `tool_execution_end` carries the tool's own result object; a stored
  /// `toolResult` message carries the same list at its top level. Both are the
  /// content array of `ToolResultMessage`, and text and image are two kinds of
  /// block in it - which is why reading only the text half is what dropped an
  /// agent's picture.
  static List<dynamic> _resultBlocks(dynamic value) {
    if (value is Map && value['content'] is List) {
      return value['content'] as List;
    }
    return const [];
  }

  static String _resultText(dynamic result) {
    final blocks = _resultBlocks(result);
    if (blocks.isEmpty) return result?.toString() ?? '';
    // Text blocks only. An image block contributes nothing to the text half of
    // a result, and joining one in is how a picture put a blank line in the
    // middle of the output its card prints.
    return blocks
        .whereType<Map<String, dynamic>>()
        .where((block) => block['type'] == 'text' || block['text'] is String)
        .map((block) => block['text'] as String? ?? '')
        .join('\n');
  }

  /// The images a tool result carries.
  ///
  /// This is where a generated image actually exists in the protocol: a
  /// `codemode` script's `image()`, a `read` of a photo, an MCP tool that
  /// returns a screenshot. The text half of the same result names the file the
  /// image was written to; the image is the half the user asked for.
  static List<PiImage> _imagesOfResult(dynamic result) {
    final imageBlocks = _resultBlocks(result)
        .where((block) => block is Map && block['type'] == 'image')
        .toList();
    if (imageBlocks.isEmpty) return const [];

    // Named by position only when there is more than one. A name is read in the
    // one case where the bytes will not draw, and three placeholders all saying
    // "image" is a list nothing can be told apart by.
    final numbered = imageBlocks.length > 1;
    final images = <PiImage>[];
    for (final block in imageBlocks) {
      final image = PiImage.fromContentBlock(
        block,
        name: numbered ? 'image ${images.length + 1}' : null,
      );
      if (image != null) images.add(image);
    }
    return images;
  }

  /// Open the device's picker and queue whatever it returns.
  ///
  /// Images are prepared here rather than at send time so the size and type
  /// problems surface while the user still has the picker's file in front of
  /// them, not after they pressed send.
  Future<void> attachImagesFromDevice() async {
    if (!canAttachImages) {
      _error = attachmentUnavailableReason;
      _notifyNow();
      return;
    }
    _error = null;
    _notifyNow();

    try {
      // A picker the user closes without choosing answers immediately in some
      // browsers and not at all in others, so this does not wait on one forever.
      final picked = await _pickImages().timeout(const Duration(minutes: 5));
      for (final image in picked) {
        await addAttachmentBytes(
          bytes: image.bytes,
          name: image.name,
          notify: false,
        );
      }
    } on TimeoutException {
      _error = 'No image was chosen.';
    } on UnsupportedError catch (error) {
      _error = error.message;
    } on ImageAttachmentError catch (error) {
      _error = error.message;
    } catch (error) {
      _error = 'That image could not be read: $error';
    }
    _notifyNow();
  }

  /// Prepare one image and queue it. The error it produces, if any, is the
  /// advice from `preparePickedImage`, shown as it is.
  Future<void> addAttachmentBytes({
    required Uint8List bytes,
    required String name,
    bool notify = true,
  }) async {
    if (_attachments.length >= maxImagesPerPrompt) {
      _error = 'A prompt can carry at most $maxImagesPerPrompt images.';
      if (notify) _notifyNow();
      return;
    }
    try {
      _attachments.add(await preparePickedImage(bytes: bytes, name: name));
      _error = null;
    } on ImageAttachmentError catch (error) {
      _error = error.message;
    }
    if (notify) _notifyNow();
  }

  void removeAttachmentAt(int index) {
    if (index < 0 || index >= _attachments.length) return;
    _attachments.removeAt(index);
    _notifyNow();
  }

  void clearAttachments() {
    if (_attachments.isEmpty) return;
    _attachments.clear();
    _notifyNow();
  }

  @visibleForTesting
  void useImagePickerForTest(
    Future<List<PickedImage>> Function() picker, {
    bool supported = true,
  }) {
    _pickImages = picker;
    _devicePickerAvailable = supported;
  }

  Future<void> submitPrompt([String? input]) async {
    final prompt = (input ?? _userInput).trim();
    if (prompt.isEmpty) return;

    // An image the model cannot see is not worth dropping quietly: the message
    // would read one way to the user and be sent another, and the reply would
    // never mention what it never saw.
    if (_attachments.isNotEmpty && !attachmentsAccepted) {
      _error = attachmentUnavailableReason;
      _notifyNow();
      return;
    }

    final images = List<PiImage>.from(_attachments);
    _userInput = '';
    _isLoading = true;
    _awaitingModel = true;
    _error = null;
    _resetRunCounters();
    _messages.add(PiMessage(
      id: 'user-${DateTime.now().microsecondsSinceEpoch}',
      role: 'user',
      content: prompt,
      timestamp: DateTime.now(),
      images: images,
    ));
    _bumpMessages();
    _trimMessages();
    _notifyNow();

    try {
      await piService.sendPrompt(prompt, images: images);
      // Only once the turn actually started. A send that failed left the images
      // where the user can see them and try again, which is the whole point of
      // showing them before sending.
      _attachments.clear();
    } catch (e) {
      _error = 'Error: $e';
      _isLoading = false;
      _awaitingModel = false;
      _notifyNow();
    }
  }

  Future<List<PiSessionInfo>> loadSessions() async {
    _loadingSessions = true;
    _error = null;
    _notifyNow();
    try {
      _sessions = await piService.listSessions();
      _loadingSessions = false;
      _notifyNow();
      return _sessions;
    } catch (e) {
      _loadingSessions = false;
      _error = 'Failed to load sessions: $e';
      _notifyNow();
      return [];
    }
  }

  /// Bring the list up to date behind the person's back.
  ///
  /// Unlike [loadSessions] this neither spins nor clears [error]: nobody asked
  /// for it, so it must not wipe a message they are still reading.
  Future<void> refreshSessions() async {
    if (_loadingSessions || _refreshingSessions) return;
    _refreshingSessions = true;
    try {
      _sessions = await piService.listSessions();
      _notifyNow();
    } catch (_) {
      // The list on screen stays as it was, and its refresh button still works.
    } finally {
      _refreshingSessions = false;
    }
  }

  /// Give a saved session a display name, and bring back the list the picker is
  /// showing.
  ///
  /// The list is reloaded rather than patched in place: the backend goes through
  /// Pi for the session that is live and edits the file for the others, and the
  /// picker should show what is actually recorded rather than what this app
  /// assumed it would become.
  ///
  /// A null or blank [name] clears the name, which leaves the first message as
  /// what the picker shows - the session is not renamed, just unnamed again.
  Future<bool> renameSession(PiSessionInfo session, String? name) async {
    _error = null;
    _notifyNow();
    try {
      final trimmed = name?.trim() ?? '';
      await piService.renameSession(session.path, trimmed.isEmpty ? null : trimmed);
      await piService.listSessions().then((value) => _sessions = value);
      // And ask what is live now. Renaming the session the app is sitting in
      // changes the app bar, and the only thing that can report that is Pi.
      await piService.refreshState();
      _notifyNow();
      return true;
    } catch (e) {
      _error = 'Could not rename that session: $e';
      _notifyNow();
      return false;
    }
  }

  /// Ask the model what [session] should be called.
  ///
  /// Returns the suggestion without applying it, so the person sees it in the
  /// rename field and can keep it, change it, or ignore it. null when the model
  /// could not be asked, with the reason left in [error] for the dialog to show.
  Future<String?> suggestSessionTitle(PiSessionInfo session) async {
    _error = null;
    _notifyNow();
    try {
      return await piService.suggestSessionTitle(session.path);
    } catch (e) {
      _error = 'The model could not name it: $e';
      _notifyNow();
      return null;
    }
  }

  /// Remove a saved session and its conversation from the list.
  ///
  /// The list is reloaded rather than dropped locally, so what the picker shows
  /// is what is on disk — including the case where the backend trashed the file
  /// instead of unlinking it and someone wants it back.
  Future<bool> deleteSession(PiSessionInfo session) async {
    _error = null;
    _notifyNow();
    try {
      await piService.deleteSession(session.path);
      _sessions = await piService.listSessions();
      _notifyNow();
      return true;
    } catch (e) {
      _error = 'Could not delete that session: $e';
      _notifyNow();
      return false;
    }
  }

  /// Start a fresh Pi session in the current working directory (like `/new` in the
  /// TUI): the chat is emptied, the directory, model and token counters are left
  /// as they are. The conversation being replaced stays on disk and is still
  /// reachable from the session picker.
  Future<bool> startNewSession() async {
    _error = null;
    _notifyNow();
    try {
      await piService.newSession();
      _clearMessages();
      _streamingMessage = null;
      _bumpMessages();
      _resetRunCounters();
      _awaitingModel = false;
      _isLoading = false;
      _sessionStats = null;
      _userInput = '';
      // Ask the backend what is live now: the new session has its own token
      // totals, and a fresh chat must not keep showing the old context bar.
      await piService.refreshState();
      // ...and then measure them. Setting the numbers to null above is only half
      // of not showing the old bar; without asking, the meter stays blank for
      // the whole of the new conversation until some run happens to settle.
      await _refreshSessionStats();
      _notifyNow();
      return true;
    } catch (e) {
      _error = 'Failed to start a new session: $e';
      _notifyNow();
      return false;
    }
  }

  /// Resume a previous Pi session (like `/resume` in the TUI): load it into
  /// the live runtime and restore its conversation in the chat.
  Future<void> resumeSession(String sessionPath) async {
    _isLoading = true;
    _resumingSession = true;
    _error = null;
    _notifyNow();
    try {
      final history = await piService.resumeSession(sessionPath);
      _loadHistory(history);
      // Pi restores the session in the directory that conversation was recorded
      // in, with its own model and its own token totals. Everything the progress
      // line shows belongs to the session being left behind, so drop it and ask
      // the backend what is live now - otherwise the app bar keeps reporting the
      // working directory from before the resume.
      _resetRunCounters();
      _sessionStats = null;
      await piService.refreshState();
      // The conversation being resumed is the one whose context matters now, and
      // it is usually the long one. Without this the bar keeps the numbers of
      // the session that was just left behind, or shows nothing at all.
      await _refreshSessionStats();
      _isLoading = false;
      _resumingSession = false;
      _notifyNow();
    } catch (e) {
      _isLoading = false;
      _resumingSession = false;
      _error = 'Failed to resume session: $e';
      _notifyNow();
    }
  }

  /// Browse the filesystem starting at the current working directory.
  Future<DirListing?> browseDirectory({String? path}) async {
    _loadingDirectories = true;
    _error = null;
    _notifyNow();
    try {
      final listing = await piService.listDirectory(path: path);
      _workingDirectory = listing.current ?? listing.path;
      _workingDirectoryDisplay = listing.cwdDisplay;
      _loadingDirectories = false;
      _notifyNow();
      return listing;
    } catch (e) {
      _loadingDirectories = false;
      _error = 'Failed to browse directories: $e';
      _notifyNow();
      return null;
    }
  }

  /// Point Pi at a new working directory. Pi restarts with a fresh session, so
  /// the current chat is cleared.
  Future<bool> setWorkingDirectory(String path) async {
    _loadingDirectories = true;
    _error = null;
    _notifyNow();
    try {
      final cwd = await piService.setWorkingDirectory(path);
      _workingDirectory = cwd;
      _workingDirectoryDisplay = null;
      // Pick up the backend's shortened "~/..." form for the app bar.
      await piService.refreshState();
      _clearMessages();
      _streamingMessage = null;
      _bumpMessages();
      _loadingDirectories = false;
      _notifyNow();
      return true;
    } catch (e) {
      _loadingDirectories = false;
      _error = 'Failed to set working directory: $e';
      _notifyNow();
      return false;
    }
  }

  /// List all files and directories in a path.
  Future<FileListing?> listFiles({String? path}) async {
    _error = null;
    try {
      final listing = await piService.listFiles(path: path);
      return listing;
    } catch (e) {
      _error = 'Failed to list files: $e';
      _notifyNow();
      return null;
    }
  }

  /// Create a new directory inside [path]. Returns the created path, or null
  /// on failure (with [error] set).
  Future<String?> createDirectory({required String name, String? path}) async {
    _error = null;
    try {
      return await piService.createDirectory(name: name, path: path);
    } catch (e) {
      _error = 'Failed to create directory: $e';
      _notifyNow();
      return null;
    }
  }

  /// The user's GitHub repositories, for the clone picker in the file browser.
  /// Returns null on failure (with [error] set).
  Future<List<GitHubRepo>?> listGitHubRepos() async {
    _error = null;
    try {
      return await piService.listGitHubRepos();
    } catch (e) {
      _error = 'Failed to list GitHub repositories: $e';
      _notifyNow();
      return null;
    }
  }

  /// Clone a GitHub repository into [path]. Returns the directory it made, or
  /// null on failure (with [error] set).
  Future<String?> cloneGitHubRepo({required String repo, String? path}) async {
    _error = null;
    try {
      return await piService.cloneGitHubRepo(repo: repo, path: path);
    } catch (e) {
      _error = 'Failed to clone: $e';
      _notifyNow();
      return null;
    }
  }

  /// Read the contents of a text file.
  Future<FileContent?> readFile(String path) async {
    _error = null;
    try {
      final content = await piService.readFile(path);
      return content;
    } catch (e) {
      _error = 'Failed to read file: $e';
      _notifyNow();
      return null;
    }
  }

  /// Rebuild the chat from messages returned by Pi after a session switch.
  void _loadHistory(List<Map<String, dynamic>> history) {
    _clearMessages();
    _streamingMessage = null;
    _bumpMessages();

    for (final raw in history) {
      final role = raw['role'] as String? ?? '';
      final timestamp = raw['timestamp'];
      final when = timestamp is num
          ? DateTime.fromMillisecondsSinceEpoch(timestamp.toInt())
          : (timestamp is String
              ? DateTime.tryParse(timestamp) ?? DateTime.now()
              : DateTime.now());

      if (role == 'user') {
        final text = _textOf(raw);
        final images = _imagesOf(raw);
        // A message that is only an image is still a message the user sent, and
        // dropping it here would make an image-only turn look like it never
        // happened when the session is opened again.
        if (text.isEmpty && images.isEmpty) continue;
        _messages.add(PiMessage(
          id: raw['id'] as String? ?? 'user-history',
          role: 'user',
          content: text,
          timestamp: when,
          images: images,
        ));
      } else if (role == 'assistant') {
        final message = PiMessage(
          id: raw['id'] as String? ?? 'assistant-history',
          role: 'assistant',
          content: _textOf(raw),
          timestamp: when,
        );
        final blocks = raw['content'];
        if (blocks is List) {
          for (final block in blocks.whereType<Map<String, dynamic>>()) {
            if (block['type'] != 'toolCall') continue;
            message.toolCalls.add(PiTool(
              id: block['id'] as String? ?? '',
              name: block['name'] as String? ?? 'tool',
              arguments:
                  (block['arguments'] as Map<String, dynamic>?) ?? const {},
            ));
          }
        }
        _messages.add(message);
      } else if (role == 'toolResult') {
        // Attach saved tool output to the matching tool call - the text half and
        // the image half, which is stored in the same content array. A resumed
        // conversation that had a picture in it has to show the picture too.
        _finishTool(
          raw['toolCallId'] as String?,
          _resultText(raw),
          images: _imagesOfResult(raw),
          isError: raw['isError'] == true,
        );
      }
    }

    _trimMessages();
  }

  Future<void> abortCurrentTask() async {
    _awaitingModel = false; // Pi also ends the run, but never leave it stuck
    try {
      await piService.abort();
    } catch (e) {
      _error = 'Failed to abort: $e';
      _notifyNow();
    }
  }

  Future<void> selectModel(PiModel model) async {
    try {
      _isLoading = true;
      _notifyNow();

      await piService.setModel(model.id, model.provider);
      // Read the state back rather than assuming the call worked: it is the only
      // way to know the model really changed, and it puts the picker back on the
      // model Pi is actually using.
      await piService.refreshState();

      _isLoading = false;
      _notifyNow();
    } catch (e) {
      _error = 'Failed to set model: $e';
      _isLoading = false;
      _notifyNow();
    }
  }

  void clearError() {
    _error = null;
    _notifyNow();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
    piService.dispose();
  }
}
