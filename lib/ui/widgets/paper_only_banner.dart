import '../../engine/manual_live_execution_guard.dart';
import '../../ui/widgets/live_manual_control_sheet.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../theme/quant_theme.dart';

class PaperOnlyGlobalBanner extends StatelessWidget {
  final ValueListenable<String>? feedDeadListenable;
  final VoidCallback? onRetryFeed;

  const PaperOnlyGlobalBanner({
    super.key,
    this.feedDeadListenable,
    this.onRetryFeed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: QuantTheme.warning,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: const BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: QuantTheme.headerNavy, width: 1),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      ManualLiveExecutionGuard.instance.bannerHeadline,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: QuantTheme.mono(
                        size: 9.5,
                        color: Colors.white,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (feedDeadListenable != null)
              ValueListenableBuilder<String>(
                valueListenable: feedDeadListenable!,
                builder: (context, deadReason, _) {
                  if (deadReason.isEmpty) return const SizedBox.shrink();
                  return Container(
                    width: double.infinity,
                    color: QuantTheme.negative,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline,
                            size: 14, color: Colors.white),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            deadReason,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QuantTheme.mono(
                              size: 9.5,
                              color: Colors.white,
                              weight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (onRetryFeed != null) ...[
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: onRetryFeed,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'RETRY',
                                style: QuantTheme.mono(
                                  size: 9,
                                  color: QuantTheme.negative,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
