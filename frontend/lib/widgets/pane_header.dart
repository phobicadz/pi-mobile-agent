import 'package:flutter/material.dart';

/// The top of one place in the app: what it is, one line about its state, and
/// what can be done there.
///
/// Every pane carries its own instead of sharing an app bar, because on a wide
/// window three of them are on screen at once and each is about something else.
class PaneHeader extends StatelessWidget {
  final String title;

  /// Spelled out on hover or long press, where [title] is a shortened form.
  final String? titleTooltip;
  final Widget? subtitle;
  final List<Widget> actions;

  const PaneHeader({
    super.key,
    required this.title,
    this.titleTooltip,
    this.subtitle,
    this.actions = const [],
  });

  static const double height = 64;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium?.copyWith(
        fontSize: 18,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
    );

    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: titleTooltip == null
                        ? text
                        : Tooltip(message: titleTooltip!, child: text),
                  ),
                  if (subtitle != null)
                    // One height whatever is in it, so titles line up across
                    // panes standing side by side.
                    SizedBox(
                      height: 26,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: DefaultTextStyle.merge(
                          style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          child: subtitle!,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}
