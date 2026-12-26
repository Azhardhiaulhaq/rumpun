import 'package:flutter/material.dart';

import '../main.dart';
import 'finance_tokens.dart';

class FinanceNavigation extends StatelessWidget {
  const FinanceNavigation({
    super.key,
    required this.selected,
    required this.onSelect,
    this.onRecord,
    this.pending = 0,
  });

  static const labels = [
    'Ringkasan',
    'Riwayat',
    'Tinjau',
    'Akun & aset',
    'Utang',
    'Tagihan',
  ];
  final int selected;
  final ValueChanged<int> onSelect;
  final VoidCallback? onRecord;
  final int pending;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = (bounds.maxWidth - 24) / scale;
        final columns = width >= 636
            ? 6
            : width < 216
            ? 2
            : 3;
        final compact = bounds.maxWidth / scale < 310;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: Column(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Keuangan',
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontSize: compact ? 20 : 25),
                      ),
                    ),
                    if (onRecord != null)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: FinanceColors.apricot,
                          foregroundColor: AppColors.deepClay,
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          textStyle: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            fontFamily: 'NotoSans',
                          ),
                        ),
                        onPressed: onRecord,
                        icon: const Icon(Icons.add, size: 20),
                        label: const Text('Catat'),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Material(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(14),
                child: Column(
                  children: [
                    for (var start = 0; start < labels.length; start += columns)
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = start; i < start + columns; i++)
                              _tab(i),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _tab(int i) => Expanded(
    child: Semantics(
      selected: i == selected,
      child: TextButton(
        onPressed: () => onSelect(i),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          minimumSize: const Size(48, 48),
          foregroundColor: i == selected
              ? AppColors.forest
              : AppColors.mutedInk,
          backgroundColor: i == selected ? FinanceColors.sage : null,
          side: i == selected
              ? const BorderSide(color: AppColors.forest)
              : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: TextStyle(
            fontFamily: 'NotoSans',
            fontSize: 13,
            fontWeight: i == selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 4,
          children: [
            Text(labels[i], textAlign: TextAlign.center),
            if (i == 2 && pending > 0)
              Text(
                '($pending)',
                style: const TextStyle(color: AppColors.deepClay),
              ),
          ],
        ),
      ),
    ),
  );
}
