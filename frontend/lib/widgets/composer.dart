import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/pi_view_model.dart';
import '../utils/responsive.dart';
import 'attachment_tray.dart';

/// Where a prompt is written: attach, type, send - and stop, while there is
/// something to stop.
class Composer extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback onStop;

  const Composer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    required this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        // The chat's own column, so the field lines up with what it answers.
        constraints: const BoxConstraints(
            maxWidth: ResponsiveSizes.chatMaxWidthDesktop + 32),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            6,
            6,
            12,
            ResponsiveSizes.inputBottomInset(
                MediaQuery.paddingOf(context).bottom),
          ),
          child: Consumer<PiViewModel>(
            builder: (context, viewModel, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // What is about to be sent, shown before it is sent.
                if (viewModel.attachments.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 0, 8),
                    child: AttachmentTray(
                      images: viewModel.attachments,
                      onRemove: viewModel.removeAttachmentAt,
                    ),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // Attaching sits next to sending rather than in a menu: the
                    // image is chosen because of what is being asked, and the two
                    // decisions happen in the same breath. It stays visible on a
                    // model that cannot see images, greyed out, so the reason is
                    // at least findable.
                    if (viewModel.deviceImagePickerAvailable)
                      IconButton(
                        icon: const Icon(Icons.add_photo_alternate_outlined),
                        color: scheme.onSurfaceVariant,
                        tooltip: viewModel.attachmentUnavailableReason ??
                            'Attach an image from this device',
                        onPressed: viewModel.canAttachImages
                            ? viewModel.attachImagesFromDevice
                            : null,
                      )
                    else
                      const SizedBox(width: 6),
                    Expanded(child: _field(context, scheme)),
                    const SizedBox(width: 8),
                    // Side by side, stop first, so send does not move when stop
                    // appears: stop takes its room from the field instead, and
                    // both stay under the thumb that has to reach them.
                    if (viewModel.isLoading) ...[
                      IconButton.filled(
                        icon: const Icon(Icons.stop),
                        tooltip: 'Stop',
                        // The error *container* rather than `error`: that pair is
                        // legible at either brightness in every scheme.
                        style: IconButton.styleFrom(
                          backgroundColor: scheme.errorContainer,
                          foregroundColor: scheme.onErrorContainer,
                          fixedSize: const Size.square(48),
                        ),
                        onPressed: onStop,
                      ),
                      const SizedBox(width: 8),
                    ],
                    IconButton.filled(
                      icon: const Icon(Icons.arrow_upward),
                      tooltip: 'Send',
                      style: IconButton.styleFrom(
                          fixedSize: const Size.square(48)),
                      onPressed: viewModel.isLoading ? null : onSend,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _field(BuildContext context, ColorScheme scheme) {
    return Focus(
      onKeyEvent: (node, event) {
        // Enter submits; Ctrl+Enter inserts a newline.
        if (event is! KeyDownEvent ||
            (event.logicalKey != LogicalKeyboardKey.enter &&
                event.logicalKey != LogicalKeyboardKey.numpadEnter)) {
          return KeyEventResult.ignored;
        }
        // While a run is in flight Enter falls through too: submitting would be
        // ignored anyway, and swallowing the key would leave no way to compose
        // the next message while the agent works.
        if (HardwareKeyboard.instance.isControlPressed ||
            context.read<PiViewModel>().isLoading) {
          return KeyEventResult.ignored;
        }
        onSend();
        return KeyEventResult.handled;
      },
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: context.read<PiViewModel>().setUserInput,
        // Grows with what is written, then scrolls: a long prompt must not push
        // the conversation it is about off the screen.
        minLines: 1,
        maxLines: 6,
        decoration: InputDecoration(
          hintText: 'Enter a prompt or command…',
          // It stays one line when stop takes its share of the row.
          hintMaxLines: 1,
          filled: true,
          fillColor: scheme.surfaceContainerHigh,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(24),
            borderSide: BorderSide.none,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
      ),
    );
  }
}
