import 'package:flutter/material.dart';

import '../main.dart';
import 'finance_tokens.dart';

class CashflowSummary extends StatelessWidget {
  const CashflowSummary({
    super.key,
    required this.income,
    required this.expense,
    required this.net,
    required this.negative,
    this.netLabel = 'Sisa bulan',
  });

  final String income;
  final String expense;
  final String net;
  final bool negative;
  final String netLabel;

  @override
  Widget build(BuildContext context) {
    final figures = [
      ('Masuk', income, AppColors.forest),
      ('Keluar', expense, AppColors.deepClay),
      (netLabel, net, negative ? AppColors.deepClay : AppColors.forest),
    ];
    const valueStyle = TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w700,
      fontFeatures: tabularNumbers,
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final columnWidth = (bounds.maxWidth - 16) / 3;
        final stacked = figures.any((figure) {
          final painter = TextPainter(
            text: TextSpan(
              text: figure.$2,
              style: DefaultTextStyle.of(context).style.merge(valueStyle),
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final wide = painter.width > columnWidth;
          painter.dispose();
          return wide;
        });
        return Flex(
          direction: stacked ? Axis.vertical : Axis.horizontal,
          spacing: 8,
          crossAxisAlignment: stacked
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, value, color) in figures)
              Flexible(
                flex: stacked ? 0 : 1,
                fit: FlexFit.tight,
                child: Wrap(
                  direction: stacked ? Axis.horizontal : Axis.vertical,
                  alignment: WrapAlignment.spaceBetween,
                  spacing: stacked ? 8 : 3,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.mutedInk,
                      ),
                    ),
                    Text(value, style: valueStyle.copyWith(color: color)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
