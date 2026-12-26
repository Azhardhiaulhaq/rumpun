import 'package:flutter/material.dart';

import '../finance/finance_tokens.dart';
import '../main.dart';
import '../tunas/tunas.dart';
import 'budget_repository.dart';

/// A budget line: how much is used, and where today falls in the month.
///
/// The tick is what makes the bar readable. 70% used is fine on the 25th and
/// a problem on the 5th.
class BudgetBar extends StatelessWidget {
  const BudgetBar({
    super.key,
    required this.spent,
    required this.limit,
    required this.level,
    this.elapsed,
    this.height = 8,
    this.track = AppColors.paleMoss,
  });

  final int spent;
  final int limit;
  final BudgetLevel level;

  /// The part of the month already gone, from 0 to 1. Null hides the tick.
  final double? elapsed;
  final double height;
  final Color track;

  @override
  Widget build(BuildContext context) {
    final share = limit <= 0 ? 0.0 : (spent / limit).clamp(0.0, 1.0);
    final tick = elapsed;
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, box) => SizedBox(
          height: height + 6,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: height,
                  width: box.maxWidth,
                  child: LinearProgressIndicator(
                    value: share,
                    color: level == BudgetLevel.ok
                        ? AppColors.forest
                        : AppColors.clay,
                    backgroundColor: track,
                  ),
                ),
              ),
              if (tick != null && tick < 1)
                Positioned(
                  left: (box.maxWidth * tick).clamp(1, box.maxWidth - 3),
                  child: Container(
                    width: 2,
                    height: height + 6,
                    color: AppColors.ink,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A name and its amount on one line, or on two when they do not both fit.
class NameAndAmount extends StatelessWidget {
  const NameAndAmount({super.key, required this.name, required this.amount});
  final Widget name;
  final Widget amount;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 12,
      children: [name, amount],
    ),
  );
}

/// How much of the budget month has passed, or null outside the current one.
double? monthElapsed(BudgetOverview budget) {
  final plan = budget.plan;
  if (plan == null || plan.daysLeft == 0) return null;
  final year = int.parse(budget.month.substring(0, 4));
  final month = int.parse(budget.month.substring(5));
  final days = DateTime(year, month + 1, 0).day;
  return (days - plan.daysLeft + 1) / days;
}

String daysLeftLabel(int days) =>
    days == 1 ? 'hari terakhir bulan ini' : '$days hari lagi';

/// The month's budget at the top of Keuangan.
class BudgetSummaryCard extends StatelessWidget {
  const BudgetSummaryCard({
    super.key,
    required this.budget,
    required this.onOpen,
    required this.onReview,
    this.hideAmounts = false,
  });

  final BudgetOverview budget;
  final VoidCallback onOpen;
  final VoidCallback onReview;
  final bool hideAmounts;

  @override
  Widget build(BuildContext context) {
    final plan = budget.plan;
    if (plan == null) return _Unset(onOpen: onOpen);
    final level = budgetLevel(
      plan.spentAtomic,
      plan.limitAtomic,
      budget.nearPercent,
    );
    final over = plan.remainingAtomic < 0;
    final flagged = [
      for (final pot in plan.pots)
        if (budget.level(pot) != BudgetLevel.ok) pot,
    ]..sort((a, b) => _use(b).compareTo(_use(a)));
    return Material(
      color: level == BudgetLevel.ok
          ? FinanceColors.sage
          : FinanceColors.warmClaySurface,
      borderRadius: BorderRadius.circular(AppRadius.container),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          over
                              ? 'Anggaran ${formatMonthLabel(budget.month)} lewat'
                              : 'Sisa anggaran ${formatMonthLabel(budget.month)}',
                          style: const TextStyle(
                            color: AppColors.mutedInk,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right,
                        size: 22,
                        color: AppColors.mutedInk,
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _show(plan.remainingAtomic.abs()),
                      style: TextStyle(
                        fontSize: 28,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: over ? AppColors.deepClay : FinanceColors.slate,
                        fontFeatures: tabularNumbers,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: BudgetBar(
                      spent: plan.spentAtomic,
                      limit: plan.limitAtomic,
                      level: level,
                      elapsed: monthElapsed(budget),
                      track: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    [
                      'Terpakai ${_show(plan.spentAtomic)} dari ${_show(plan.limitAtomic)}',
                      if (plan.daysLeft > 0) daysLeftLabel(plan.daysLeft),
                    ].join(', '),
                    style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                  if (flagged.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Perlu dijaga: ${_names(flagged)}.',
                      style: const TextStyle(
                        color: AppColors.deepClay,
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const Divider(height: 1, color: Colors.white, thickness: 1.5),
          InkWell(
            onTap: onReview,
            child: const Padding(
              padding: EdgeInsets.fromLTRB(18, 0, 12, 0),
              child: SizedBox(
                height: 50,
                child: Row(
                  children: [
                    Icon(
                      Icons.event_note_outlined,
                      size: 20,
                      color: AppColors.forest,
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Evaluasi mingguan',
                        style: TextStyle(
                          color: AppColors.forest,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 22,
                      color: AppColors.forest,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _show(int atomic) {
    final money = budget.money(atomic);
    return hideAmounts ? money.masked : money.format();
  }

  static double _use(BudgetPot pot) => pot.spentAtomic / pot.limitAtomic;

  static String _names(List<BudgetPot> pots) {
    final names = [for (final pot in pots) pot.name];
    if (names.length == 1) return names.single;
    if (names.length <= 3) {
      return '${names.take(names.length - 1).join(', ')} dan ${names.last}';
    }
    return '${names.take(2).join(', ')} dan ${names.length - 2} pos lain';
  }
}

class _Unset extends StatelessWidget {
  const _Unset({required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Material(
    color: FinanceColors.sage,
    borderRadius: BorderRadius.circular(AppRadius.container),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onOpen,
      child: const Padding(
        padding: EdgeInsets.fromLTRB(14, 14, 18, 16),
        child: Row(
          children: [
            Tunas(size: 72),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Pasang anggaran bulanan',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Tentukan batas belanja rumah, lalu bagi ke beberapa pos. Kamu dapat kabar saat hampir habis.',
                    style: TextStyle(
                      color: AppColors.mutedInk,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Atur anggaran',
                    style: TextStyle(
                      color: AppColors.forest,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The one-line version for Beranda.
class BudgetLine extends StatelessWidget {
  const BudgetLine({
    super.key,
    required this.budget,
    required this.onOpen,
    this.hideAmounts = false,
  });

  final BudgetOverview budget;
  final VoidCallback onOpen;
  final bool hideAmounts;

  @override
  Widget build(BuildContext context) {
    final plan = budget.plan;
    if (plan == null) return const SizedBox.shrink();
    final level = budgetLevel(
      plan.spentAtomic,
      plan.limitAtomic,
      budget.nearPercent,
    );
    final over = plan.remainingAtomic < 0;
    final money = budget.money(plan.remainingAtomic.abs());
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            NameAndAmount(
              name: Text(
                over ? 'Anggaran lewat' : 'Sisa anggaran bulan ini',
                style: const TextStyle(color: AppColors.mutedInk),
              ),
              amount: Text(
                hideAmounts ? money.masked : money.format(),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: over ? AppColors.deepClay : FinanceColors.slate,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ),
            const SizedBox(height: 6),
            BudgetBar(
              spent: plan.spentAtomic,
              limit: plan.limitAtomic,
              level: level,
              elapsed: monthElapsed(budget),
              height: 6,
            ),
          ],
        ),
      ),
    );
  }
}
