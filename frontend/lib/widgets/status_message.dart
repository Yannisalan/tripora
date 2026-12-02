import 'package:flutter/material.dart';

import '../core/l10n/ai_presentation_strings.dart';
import '../core/theme/app_theme.dart';

/// Kind of status a message reports. Each kind has its own icon and a
/// spoken name, so a state never depends on colour alone.
enum StatusKind { success, info, warning, error }

extension StatusKindStyle on StatusKind {
  IconData get icon {
    switch (this) {
      case StatusKind.success:
        return Icons.check_circle_outline;
      case StatusKind.info:
        return Icons.info_outline;
      case StatusKind.warning:
        return Icons.warning_amber_rounded;
      case StatusKind.error:
        return Icons.error_outline;
    }
  }

  /// Theme status colour (light/dark aware, AA-checked in app_theme.dart).
  Color color(BuildContext context) {
    final status = context.appStatus;
    switch (this) {
      case StatusKind.success:
        return status.success;
      case StatusKind.info:
        return status.info;
      case StatusKind.warning:
        return status.warning;
      case StatusKind.error:
        return status.error;
    }
  }

  /// Spoken status name, read before the message ("Error, ...").
  String label(BuildContext context) =>
      context.trPresentation('status.$name');
}

/// Inline status message: tinted panel, icon, optional bold title,
/// message, and optional actions (Retry, Dismiss...).
///
/// Semantics: the icon carries the spoken status name and is merged with
/// the title and message into one node, so it is read once. The actions
/// stay separate buttons. [liveRegion] is off by default: callers turn it
/// on only when nothing else (a SnackBar, for example) reports the same
/// thing.
class StatusMessage extends StatelessWidget {
  const StatusMessage({
    super.key,
    required this.kind,
    required this.message,
    this.title,
    this.actions = const [],
    this.liveRegion = false,
    this.messageKey,
  });

  final StatusKind kind;
  final String? title;
  final String message;
  final List<Widget> actions;
  final bool liveRegion;
  final Key? messageKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final accent = kind.color(context);

    return Semantics(
      container: true,
      liveRegion: liveRegion,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(14, 14, 14, actions.isEmpty ? 14 : 8),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: accent.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MergeSemantics(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    kind.icon,
                    color: accent,
                    size: 20,
                    semanticLabel: kind.label(context),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (title != null) ...[
                          Text(
                            title!,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.45,
                              fontWeight: FontWeight.w700,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                        ],
                        Text(
                          message,
                          key: messageKey,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: colors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 6),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 4,
                  children: actions,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// SnackBar with a status icon (and spoken status name) in front of the
/// message. The background colours stay the screen's existing ones.
SnackBar statusSnackBar(
  BuildContext context, {
  required StatusKind kind,
  required String message,
  required Color backgroundColor,
  TextStyle? textStyle,
  ShapeBorder? shape,
  EdgeInsetsGeometry? margin,
}) {
  final label = kind.label(context);

  return SnackBar(
    backgroundColor: backgroundColor,
    behavior: SnackBarBehavior.floating,
    shape: shape,
    margin: margin,
    content: Builder(
      builder: (context) {
        // Same colour as the SnackBar text, whatever the theme sets.
        final style = DefaultTextStyle.of(context).style.merge(textStyle);
        return MergeSemantics(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                kind.icon,
                size: 20,
                color: style.color,
                semanticLabel: label,
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(message, style: textStyle)),
            ],
          ),
        );
      },
    ),
  );
}
