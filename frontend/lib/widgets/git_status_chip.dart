import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/pi_models.dart';
import '../providers/pi_view_model.dart';

/// The git branch and what it has to push or pull, for the header of the pane
/// that lists what changed.
///
/// Whether the tree is dirty or mid-conflict is in the tooltip, because that is
/// a sentence and the line has no room for one.
class GitStatusChip extends StatelessWidget {
  const GitStatusChip({super.key});

  @override
  Widget build(BuildContext context) {
    return Selector<PiViewModel, (String?, GitStatus?)>(
      // The pair, not just the name: the counts behind the tooltip change while
      // the branch stays the same, and a tooltip that keeps describing an older
      // working tree is worse than no tooltip.
      selector: (_, viewModel) => (viewModel.gitBranch, viewModel.gitStatus),
      builder: (context, selected, _) {
        final (branchName, git) = selected;
        if (branchName == null || branchName.isEmpty) {
          return const SizedBox.shrink();
        }

        final ahead = git?.ahead ?? 0;
        final behind = git?.behind ?? 0;
        // What a branch is called, and whether it has something to push or pull.
        // The rest of the working tree is in the tooltip.
        final label = [
          branchName,
          if (ahead > 0) '$ahead ahead',
          if (behind > 0) '$behind behind',
        ].join(', ');

        return Tooltip(
          message: git?.describe() ?? branchName,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.merge_type,
                size: 14,
                // A conflict is the one state here a person has to act on, so it
                // takes the theme's own error colour rather than one of its own.
                color: (git?.conflicted ?? 0) > 0
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(label, overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ],
          ),
        );
      },
    );
  }
}
