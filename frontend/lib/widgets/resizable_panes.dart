import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/appearance_controller.dart';
import '../utils/responsive.dart';

/// The chat with a pane on one side of it or both, and a bar between them to
/// drag.
///
/// A widget of its own so that a drag is a layout and nothing more: the panes are
/// handed in already built, so moving a bar gives them another width without
/// rebuilding a conversation sixty times a second.
class ResizablePanes extends StatefulWidget {
  final Widget side;
  final Widget chat;

  /// Null where there is no room for a third pane.
  final Widget? edits;

  /// The chat has been given another width, so its text has wrapped differently.
  final VoidCallback? onChatResized;

  const ResizablePanes({
    super.key,
    required this.side,
    required this.chat,
    this.edits,
    this.onChatResized,
  });

  @override
  State<ResizablePanes> createState() => _ResizablePanesState();
}

class _ResizablePanesState extends State<ResizablePanes> {
  /// The width under the pointer, while there is one. Only where it is let go is
  /// worth remembering.
  ({SizedPane pane, double width})? _drag;

  void _resize(SizedPane pane, double width) {
    setState(() => _drag = (pane: pane, width: width));
    widget.onChatResized?.call();
  }

  void _keep() {
    final drag = _drag;
    if (drag == null) return;
    context.read<AppearanceController>().setPaneWidth(drag.pane, drag.width);
    setState(() => _drag = null);
  }

  void _reset(SizedPane pane) {
    context.read<AppearanceController>().setPaneWidth(pane, null);
    widget.onChatResized?.call();
  }

  @override
  Widget build(BuildContext context) {
    final stored = context.select<AppearanceController, (double?, double?)>(
        (a) => (a.paneWidth(SizedPane.side), a.paneWidth(SizedPane.edits)));
    final edits = widget.edits;

    return LayoutBuilder(
      builder: (context, constraints) {
        final total = constraints.maxWidth;
        final widths = ResponsiveSizes.paneWidths(
          total,
          side: _drag?.pane == SizedPane.side ? _drag!.width : stored.$1,
          edits: _drag?.pane == SizedPane.edits ? _drag!.width : stored.$2,
          hasEdits: edits != null,
        );

        // How wide one pane may be dragged with the other left where it is.
        double limit(double max, double other) =>
            (total - other - ResponsiveSizes.chatPaneMinWidth).clamp(0.0, max);

        return Stack(
          children: [
            Row(
              children: [
                SizedBox(width: widths.side, child: widget.side),
                const SizedBox(width: _PaneBar.width),
                Expanded(child: widget.chat),
                if (edits != null) ...[
                  const SizedBox(width: _PaneBar.width),
                  SizedBox(width: widths.edits, child: edits),
                ],
              ],
            ),
            Positioned(
              left: widths.side - _PaneBar.reach,
              top: 0,
              bottom: 0,
              child: _PaneBar(
                label: 'Width of the pane beside the chat',
                paneWidth: widths.side,
                min: ResponsiveSizes.sidePaneMinWidth,
                max: limit(ResponsiveSizes.sidePaneMaxWidth, widths.edits),
                growsRight: true,
                onResize: (width) => _resize(SizedPane.side, width),
                onDone: _keep,
                onReset: () => _reset(SizedPane.side),
              ),
            ),
            if (edits != null)
              Positioned(
                right: widths.edits - _PaneBar.reach,
                top: 0,
                bottom: 0,
                child: _PaneBar(
                  label: 'Width of the edits',
                  paneWidth: widths.edits,
                  min: ResponsiveSizes.editsPaneMinWidth,
                  max: limit(ResponsiveSizes.editsPaneMaxWidth, widths.side),
                  // This pane is on the far side of its bar.
                  growsRight: false,
                  onResize: (width) => _resize(SizedPane.edits, width),
                  onDone: _keep,
                  onReset: () => _reset(SizedPane.edits),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The bar between two panes. Drag it to resize, double-click it to put the pane
/// back to the width it came with.
class _PaneBar extends StatefulWidget {
  /// What is painted.
  static const double width = 4;

  /// How far past the painted bar, on each side, it can still be caught. Four
  /// pixels is a thing to see, not a thing to hit.
  static const double reach = 5;

  final String label;

  /// The width of the pane this bar sizes.
  final double paneWidth;
  final double min;
  final double max;
  final bool growsRight;
  final ValueChanged<double> onResize;
  final VoidCallback onDone;
  final VoidCallback onReset;

  const _PaneBar({
    required this.label,
    required this.paneWidth,
    required this.min,
    required this.max,
    required this.growsRight,
    required this.onResize,
    required this.onDone,
    required this.onReset,
  });

  @override
  State<_PaneBar> createState() => _PaneBarState();
}

class _PaneBarState extends State<_PaneBar> {
  bool _hovered = false;

  /// Where the drag began and how wide the pane was. Measured from there rather
  /// than added up move by move, so a pointer that overshoots the limit and comes
  /// back finds the bar still under it.
  ({double x, double width})? _start;

  /// What a screen reader's "increase" and "decrease" move it by.
  static const double _step = 40;

  void _nudge(double by) {
    widget.onResize((widget.paneWidth + by).clamp(widget.min, widget.max));
    widget.onDone();
  }

  void _end() {
    if (_start == null) return;
    setState(() => _start = null);
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Semantics(
      slider: true,
      label: widget.label,
      value: '${widget.paneWidth.round()} pixels',
      increasedValue: '${(widget.paneWidth + _step).round()} pixels',
      decreasedValue: '${(widget.paneWidth - _step).round()} pixels',
      onIncrease: () => _nudge(_step),
      onDecrease: () => _nudge(-_step),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          dragStartBehavior: DragStartBehavior.down,
          onDoubleTap: widget.onReset,
          onHorizontalDragStart: (details) => setState(() =>
              _start = (x: details.globalPosition.dx, width: widget.paneWidth)),
          onHorizontalDragUpdate: (details) {
            final start = _start;
            if (start == null) return;
            final moved = details.globalPosition.dx - start.x;
            widget.onResize((start.width + (widget.growsRight ? moved : -moved))
                .clamp(widget.min, widget.max));
          },
          onHorizontalDragEnd: (_) => _end(),
          onHorizontalDragCancel: _end,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _PaneBar.reach),
            child: ColoredBox(
              color: _hovered || _start != null
                  ? scheme.primary
                  : scheme.outlineVariant,
              child: const SizedBox(
                  width: _PaneBar.width, height: double.infinity),
            ),
          ),
        ),
      ),
    );
  }
}
