import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/pi_models.dart';
import '../providers/pi_view_model.dart';
import '../utils/tool_step.dart' show baseName;
import 'pane_header.dart';
import 'session_rename_dialog.dart';

/// The saved conversations: open one, start one, name one, throw one away.
class SessionsPane extends StatefulWidget {
  /// Whether this pane is the one being looked at. Coming back to it reloads
  /// the list, the way opening the sheet it replaced did.
  final bool active;

  /// A conversation was chosen - an old one or a new one - so the chat is what
  /// should be on screen now.
  final VoidCallback onOpened;

  final Future<void> Function() onNewSession;

  /// Whether to say what this pane is. Not needed under a tab that already does.
  final bool titled;

  const SessionsPane({
    super.key,
    required this.active,
    required this.onOpened,
    required this.onNewSession,
    this.titled = true,
  });

  @override
  State<SessionsPane> createState() => _SessionsPaneState();
}

class _SessionsPaneState extends State<SessionsPane> {
  PiViewModel? _observed;
  String? _livePath;
  String? _liveName;
  bool _wasRunning = false;

  @override
  void initState() {
    super.initState();
    // Not during the build that mounts this: loading notifies the provider
    // above it, which would mark it dirty in the middle of that build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<PiViewModel>().loadSessions();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewModel = context.read<PiViewModel>();
    if (identical(viewModel, _observed)) return;
    _observed?.removeListener(_onViewModelChanged);
    _observed = viewModel..addListener(_onViewModelChanged);
    _livePath = viewModel.liveSessionPath;
    _liveName = viewModel.sessionName;
    _wasRunning = viewModel.isLoading;
  }

  @override
  void didUpdateWidget(SessionsPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.read<PiViewModel>().loadSessions();
      });
    }
  }

  /// Keep up with the live conversation while the list is on screen.
  ///
  /// A sheet was thrown away before it could go stale; a pane beside the chat is
  /// not. The backend reads every saved file to answer, so it is asked only when
  /// something it lists has changed: which conversation is live, what it is
  /// called, or - once, after its first run - that it exists at all.
  void _onViewModelChanged() {
    final viewModel = _observed!;
    final moved = viewModel.liveSessionPath != _livePath ||
        viewModel.sessionName != _liveName;
    final runEnded = _wasRunning && !viewModel.isLoading;
    _livePath = viewModel.liveSessionPath;
    _liveName = viewModel.sessionName;
    _wasRunning = viewModel.isLoading;
    if (!widget.active) return;

    final unlisted = _livePath != null &&
        !viewModel.sessions.any((session) => session.path == _livePath);
    if (moved || (runEnded && unlisted)) viewModel.refreshSessions();
  }

  @override
  void dispose() {
    _observed?.removeListener(_onViewModelChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (sessions, loading, livePath, running, resuming) = context
        .select<PiViewModel, (List<PiSessionInfo>, bool, String?, bool, bool)>(
            (vm) => (
                  vm.sessions,
                  vm.loadingSessions,
                  vm.liveSessionPath,
                  vm.isLoading,
                  vm.resumingSession,
                ));
    final theme = Theme.of(context);
    final count =
        loading && sessions.isEmpty ? 'Loading…' : '${sessions.length} saved';

    return Column(
      children: [
        PaneHeader(
          title: widget.titled ? 'Sessions' : count,
          subtitle: widget.titled ? Text(count) : null,
          actions: [
            if (loading)
              const Padding(
                padding: EdgeInsets.all(14),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Refresh',
                onPressed: () => context.read<PiViewModel>().loadSessions(),
              ),
            // Starting over mid-run would throw away a reply still being
            // written.
            TextButton.icon(
              icon: const Icon(Icons.add, size: 20),
              label: const Text('New'),
              onPressed: running ? null : _startNew,
            ),
          ],
        ),
        Expanded(
          child: sessions.isEmpty
              ? Center(
                  child: Text(
                    loading ? 'Loading sessions…' : 'No saved sessions found.',
                    style: theme.textTheme.bodyMedium,
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                  itemCount: sessions.length,
                  itemBuilder: (context, index) => _SessionRow(
                    session: sessions[index],
                    isLive:
                        livePath != null && livePath == sessions[index].path,
                    // A second resume started over the first would race the
                    // history being loaded into the live session.
                    onTap: resuming ? null : () => _open(sessions[index]),
                    onRename: () => _rename(sessions[index]),
                    onDelete: () => _confirmDelete(sessions[index]),
                  ),
                ),
        ),
      ],
    );
  }

  Future<void> _startNew() async {
    widget.onOpened();
    await widget.onNewSession();
  }

  void _open(PiSessionInfo session) {
    final viewModel = context.read<PiViewModel>();
    widget.onOpened();
    // The one already open needs no restoring, only looking at.
    if (session.path == viewModel.liveSessionPath) return;
    viewModel.resumeSession(session.path);
  }

  /// The dialog is a widget of its own because it holds a text controller, and a
  /// controller disposed by whoever opened the dialog is gone before the dialog
  /// has finished animating out.
  Future<void> _rename(PiSessionInfo session) => showDialog<void>(
        context: context,
        builder: (_) => SessionRenameDialog(
          session: session,
          viewModel: context.read<PiViewModel>(),
        ),
      );

  /// Ask before a session is deleted, then delete it: this removes a
  /// conversation, not a listing of one.
  Future<void> _confirmDelete(PiSessionInfo session) async {
    final viewModel = context.read<PiViewModel>();
    final theme = Theme.of(context);
    final named = _isNamed(session);

    final deleted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this session?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _titleOf(session),
              style: theme.textTheme.titleMedium?.copyWith(
                fontStyle: named ? null : FontStyle.italic,
                color: named ? null : theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Text(
              '${session.messageCount} messages in '
              '${session.cwd.isEmpty ? 'an unknown directory' : session.cwd}.\n\n'
              'The conversation goes with it. Where the machine has a trash '
              'command the file is trashed rather than erased, which is the same '
              'way the Pi session picker removes one.',
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (deleted == true) await viewModel.deleteSession(session);
  }
}

bool _isNamed(PiSessionInfo session) => session.name?.trim().isNotEmpty == true;

/// A session's name, or the first thing said in it.
String _titleOf(PiSessionInfo session) => _isNamed(session)
    ? session.name!.trim()
    : (session.preview.isNotEmpty ? session.preview : '(empty session)');

String _ageOf(DateTime time) {
  final diff = DateTime.now().difference(time);
  if (diff.inMinutes < 1) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  return time.toLocal().toString().split(' ').first;
}

enum _RowAction { rename, delete }

class _SessionRow extends StatelessWidget {
  final PiSessionInfo session;

  /// The conversation being had. Its file is open and still being appended to,
  /// so it can be renamed but not deleted.
  final bool isLive;

  final VoidCallback? onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const _SessionRow({
    required this.session,
    required this.isLive,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final named = _isNamed(session);
    final quiet = isLive ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;

    return ListTile(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      contentPadding: const EdgeInsets.only(left: 12),
      selected: isLive,
      selectedColor: scheme.onPrimaryContainer,
      selectedTileColor: scheme.primaryContainer,
      title: Text(
        _titleOf(session),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: isLive ? FontWeight.w600 : null,
          // An unnamed one shows what was said in it, which is a quotation and
          // not its name.
          fontStyle: named ? null : FontStyle.italic,
          color: isLive
              ? scheme.onPrimaryContainer
              : (named ? scheme.onSurface : scheme.onSurfaceVariant),
        ),
      ),
      subtitle: Tooltip(
        message: session.cwd.isEmpty ? 'Unknown directory' : session.cwd,
        child: Text(
          '${session.cwd.isEmpty ? 'unknown directory' : baseName(session.cwd)}'
          ' · ${session.messageCount} messages · ${_ageOf(session.modified)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: quiet),
        ),
      ),
      onTap: onTap,
      trailing: PopupMenuButton<_RowAction>(
        icon: Icon(Icons.more_vert, color: quiet),
        tooltip: 'Rename or delete',
        onSelected: (action) => switch (action) {
          _RowAction.rename => onRename(),
          _RowAction.delete => onDelete(),
        },
        itemBuilder: (_) => [
          const PopupMenuItem(
            value: _RowAction.rename,
            child: _MenuLabel(icon: Icons.edit_outlined, label: 'Rename'),
          ),
          PopupMenuItem(
            value: _RowAction.delete,
            enabled: !isLive,
            child: _MenuLabel(
              icon: Icons.delete_outline,
              label: isLive ? 'Open now, so it can’t be deleted' : 'Delete',
              // Red only where it can be pressed: painting the one that cannot
              // be deleted red too would make the colour mean nothing.
              color: isLive ? null : scheme.error,
            ),
          ),
        ],
      ),
    );
  }
}

class _MenuLabel extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;

  const _MenuLabel({required this.icon, required this.label, this.color});

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Flexible(child: Text(label, style: TextStyle(color: color))),
        ],
      );
}
