import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/pi_models.dart';
import '../providers/appearance_controller.dart';
import '../providers/pi_view_model.dart';
import '../utils/chat_palette.dart';
import '../utils/code_highlight.dart';
import '../utils/session_edits.dart';
import '../utils/tool_step.dart';
import 'diff_block.dart';
import 'git_status_chip.dart';
import 'pane_header.dart';

/// Rebuilds [builder] when the set of finished edits changes, and at no other
/// time: the view model notifies for every streamed token, and none of those
/// changes a file.
class SessionEditsBuilder extends StatelessWidget {
  final Widget Function(BuildContext context, List<FileEdit> edits) builder;

  const SessionEditsBuilder({super.key, required this.builder});

  @override
  Widget build(BuildContext context) =>
      Selector<PiViewModel, (List<PiTool>, String?)>(
        selector: (_, viewModel) => (
          viewModel.editCalls.where(didEdit).toList(),
          viewModel.workingDirectory
        ),
        shouldRebuild: (before, after) =>
            before.$2 != after.$2 || !listEquals(before.$1, after.$1),
        builder: (context, state, _) =>
            builder(context, editsOf(state.$1, cwd: state.$2)),
      );
}

/// The files Pi changed in this conversation, and what it changed in each.
class EditsPane extends StatelessWidget {
  /// Puts a file's path in the prompt being written.
  final void Function(String reference) onUseInPrompt;

  const EditsPane({super.key, required this.onUseInPrompt});

  @override
  Widget build(BuildContext context) {
    final fontScale =
        context.select<AppearanceController, double>((a) => a.fontScale);
    final cwd =
        context.select<PiViewModel, String?>((vm) => vm.workingDirectory);

    return SessionEditsBuilder(
      builder: (context, edits) {
        final added = edits.fold(0, (sum, e) => sum + e.added);
        final removed = edits.fold(0, (sum, e) => sum + e.removed);

        return Column(
          children: [
            PaneHeader(
              title: switch (edits.length) {
                0 => 'Edits',
                1 => '1 file edited',
                final n => '$n files edited',
              },
              subtitle: const GitStatusChip(),
              actions: [
                _Counts(added: added, removed: removed),
                const SizedBox(width: 8),
              ],
            ),
            Expanded(
              child: edits.isEmpty
                  ? const _NoEdits()
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      itemCount: edits.length + 1,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) => index == edits.length
                          ? const _WhatIsListed()
                          : _FileCard(
                              key: ValueKey(edits[index].path),
                              edit: edits[index],
                              directory: _directoryOf(edits[index].path, cwd),
                              fontScale: fontScale,
                              onUseInPrompt: onUseInPrompt,
                            ),
                    ),
            ),
          ],
        );
      },
    );
  }

  /// Where a file is, from the directory Pi works in when it is inside it.
  static String _directoryOf(String path, String? cwd) {
    final relative = relativeTo(cwd, path);
    final slash = relative.lastIndexOf('/');
    if (slash < 0) return '';
    return slash == 0 ? '/' : relative.substring(0, slash);
  }
}

class _FileCard extends StatefulWidget {
  final FileEdit edit;
  final String directory;
  final double fontScale;
  final void Function(String reference) onUseInPrompt;

  const _FileCard({
    super.key,
    required this.edit,
    required this.directory,
    required this.fontScale,
    required this.onUseInPrompt,
  });

  @override
  State<_FileCard> createState() => _FileCardState();
}

class _FileCardState extends State<_FileCard> {
  /// How many changes to one file are shown before the rest are offered. A file
  /// Pi went back to twenty times would otherwise be most of the pane.
  static const _shownChanges = 4;

  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final palette = ChatPalette.from(theme);
    final edit = widget.edit;
    final language =
        isProsePath(edit.path) ? 'plaintext' : languageForPath(edit.path);
    final hunks = _all || edit.hunks.length <= _shownChanges
        ? edit.hunks
        // The latest, because they are what the file says now.
        : edit.hunks.sublist(edit.hunks.length - _shownChanges);
    final where = [
      if (widget.directory.isNotEmpty) widget.directory,
      if (edit.whole) 'whole file written',
    ].join(', ');

    Widget half(String text, {required bool added}) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: DiffBlock(
            source: text,
            sign: added ? '+' : '\u2212',
            language: language,
            palette: palette,
            signal: added ? palette.diffAdded : palette.diffRemoved,
            background: added ? palette.addedBlock : palette.removedBlock,
            fontScale: widget.fontScale,
          ),
        );

    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 4, 2),
            child: Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: edit.path,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          baseName(edit.path),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (where.isNotEmpty)
                          Text(
                            where,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Four-figure counts shrink rather than push the name out of a
                // pane that has been dragged narrow.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 76),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _Counts(added: edit.added, removed: edit.removed),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.reply, size: 20),
                  color: scheme.onSurfaceVariant,
                  tooltip: 'Put this file in the prompt',
                  onPressed: () => widget.onUseInPrompt(edit.path),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (edit.hunks.length > _shownChanges)
                    TextButton(
                      onPressed: () => setState(() => _all = !_all),
                      child: Text(_all
                          ? 'Show the last $_shownChanges changes'
                          : 'Show all ${edit.hunks.length} changes'),
                    ),
                  for (final (index, hunk)
                      in hunks.map((h) => h.dedented).indexed) ...[
                    if (index > 0) const SizedBox(height: 8),
                    if (hunk.removed.isNotEmpty)
                      half(hunk.removed, added: false),
                    if (hunk.added.isNotEmpty) half(hunk.added, added: true),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// `+40 −2`, in the diff's own colours.
class _Counts extends StatelessWidget {
  final int added;
  final int removed;

  const _Counts({required this.added, required this.removed});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = ChatPalette.from(theme);
    // The header is on the page and a card is a step off it. One surface to
    // measure against is enough: what clears the card clears the page.
    final surface = theme.colorScheme.surfaceContainerLow;

    Text count(String text, Color color) => Text(
          text,
          style: TextStyle(
            fontFamily: 'JetBrainsMono',
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: legibleOn(color, surface),
          ),
        );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (added > 0) count('+$added', palette.diffAdded),
        if (added > 0 && removed > 0) const SizedBox(width: 8),
        if (removed > 0) count('\u2212$removed', palette.diffRemoved),
      ],
    );
  }
}

/// What the list can and cannot know, said where its end is.
class _WhatIsListed extends StatelessWidget {
  const _WhatIsListed();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      'Files Pi changed by running a command are not listed.',
      textAlign: TextAlign.center,
      style: theme.textTheme.bodySmall
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }
}

class _NoEdits extends StatelessWidget {
  const _NoEdits();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('No edits yet', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              'Files Pi edits or writes in this session show up here.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
