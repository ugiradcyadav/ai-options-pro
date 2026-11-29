import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../core/app_error_logger.dart';
import '../theme/quant_theme.dart';

class DataHealthChip extends StatelessWidget {
  final ValueListenable<TypedFeedHealthState> healthListenable;
  final bool darkSurface;

  const DataHealthChip({
    super.key,
    required this.healthListenable,
    this.darkSurface = false,
  });

  Color _colorFor(FeedHealthLevel level) {
    switch (level) {
      case FeedHealthLevel.live:
        return QuantTheme.positive;
      case FeedHealthLevel.delayed:
        return QuantTheme.warning;
      case FeedHealthLevel.failed:
        return QuantTheme.negative;
    }
  }

  void _showDiagnosticsSheet(BuildContext context, TypedFeedHealthState state) {
    final errors = AppErrorLogger.recentErrors;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Feed Health & Error Diagnostics',
                        style: QuantTheme.heading(size: 13.5)),
                    QuantBadge(
                      text: state.level.name.toUpperCase(),
                      color: _colorFor(state.level),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  state.reason.isEmpty
                      ? 'Feed operating normally.'
                      : state.reason,
                  style: QuantTheme.mono(
                    size: 10.5,
                    color: _colorFor(state.level),
                  ),
                ),
                const Divider(color: QuantTheme.border, height: 18),
                if (errors.isEmpty)
                  Text(
                    'No runtime errors recorded in this session.',
                    style: QuantTheme.label(size: 11),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: errors.length > 20 ? 20 : errors.length,
                      separatorBuilder: (_, __) =>
                          const Divider(color: QuantTheme.border, height: 10),
                      itemBuilder: (_, i) {
                        final e = errors[i];
                        final ts = DateFormat('HH:mm:ss').format(
                          DateTime.fromMillisecondsSinceEpoch(e.timestampMs),
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$ts • ${e.source}',
                              style: QuantTheme.mono(
                                size: 9.5,
                                color: QuantTheme.warning,
                                weight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              e.message,
                              style: QuantTheme.label(
                                size: 10.5,
                                color: QuantTheme.textPrimary,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TypedFeedHealthState>(
      valueListenable: healthListenable,
      builder: (context, state, _) {
        final col = _colorFor(state.level);
        return GestureDetector(
          onTap: () => _showDiagnosticsSheet(context, state),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 190),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            decoration: BoxDecoration(
              color: darkSurface
                  ? col.withOpacity(0.24)
                  : col.withOpacity(0.12),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: darkSurface
                    ? col.withOpacity(0.75)
                    : col.withOpacity(0.5),
                width: 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.circle, size: 8, color: col),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    state.chipLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QuantTheme.mono(
                      size: 9.5,
                      color: col,
                      weight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
