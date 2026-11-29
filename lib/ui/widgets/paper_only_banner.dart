import 'package:flutter/material.dart';
import '../theme/quant_theme.dart';

class PaperOnlyGlobalBanner extends StatelessWidget {
  const PaperOnlyGlobalBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: QuantTheme.warning,
      child: SafeArea(
        bottom: false,
        child: Container(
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
                  'PAPER ONLY • NOT INVESTMENT ADVICE • LIVE ORDERS DISABLED',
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
      ),
    );
  }
}
