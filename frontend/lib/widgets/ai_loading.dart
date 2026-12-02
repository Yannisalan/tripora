import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../core/l10n/ai_loading_strings.dart';
import '../core/theme/app_theme.dart';

/// Shared pieces for AI loading feedback (planner generation, regeneration,
/// AI date edits, swaps).
///
/// Announcement rules:
/// - Starts are announced once through [AiAnnouncer], because nothing else
///   speaks them.
/// - Completions and failures that already show a SnackBar, or an inline
///   error with a live region, are NOT announced again here. SnackBar is a
///   live region, so a second announcement would double-speak.
/// - Spinners and the wait hint are never live regions, so animation
///   frames and the reassurance text are not read out repeatedly.
class AiAnnouncer {
  AiAnnouncer._();

  /// Sends one polite announcement for [context]'s view.
  static void announce(BuildContext context, String message) {
    final view = View.maybeOf(context);
    if (view == null || message.isEmpty) return;
    SemanticsService.sendAnnouncement(
      view,
      message,
      Directionality.of(context),
    );
  }
}

/// The honest "this can take about a minute" line under an AI loading
/// title. After [reassureAfter] it adds a reassurance line. There is no
/// percentage, no stages and no fake progress: the indicator above stays
/// indeterminate.
class AiWaitHint extends StatefulWidget {
  const AiWaitHint({
    super.key,
    required this.message,
    this.textAlign = TextAlign.center,
    this.reassureAfter = defaultReassureAfter,
  });

  /// When the reassurance appears. Well inside the 60 s request timeout.
  static const Duration defaultReassureAfter = Duration(seconds: 20);

  final String message;
  final TextAlign textAlign;
  final Duration reassureAfter;

  @override
  State<AiWaitHint> createState() => _AiWaitHintState();
}

class _AiWaitHintState extends State<AiWaitHint> {
  Timer? _timer;
  bool _reassure = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.reassureAfter, () {
      if (mounted) setState(() => _reassure = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = aiWaitHintStyle(context);
    final crossAxis = widget.textAlign == TextAlign.center
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: crossAxis,
      children: [
        Text(
          widget.message,
          key: const Key('ai-wait-hint'),
          textAlign: widget.textAlign,
          style: style,
        ),
        if (_reassure) ...[
          const SizedBox(height: 6),
          Text(
            context.trAiLoading('aiLoading.stillWorking'),
            key: const Key('ai-wait-reassurance'),
            textAlign: widget.textAlign,
            style: style,
          ),
        ],
      ],
    );
  }
}

/// One text style for every AI loading hint.
TextStyle aiWaitHintStyle(BuildContext context) => TextStyle(
      fontFamily: 'Manrope',
      fontSize: 13,
      height: 1.5,
      color: context.triporaColors.textMuted,
    );
