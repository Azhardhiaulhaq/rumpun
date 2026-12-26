import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../finance/finance_tokens.dart';
import '../main.dart';
import 'budget_card.dart';
import 'budget_editor_screen.dart';
import 'budget_repository.dart';
import 'weekly_review_screen.dart';

/// The month's budget, pot by pot.
class BudgetScreen extends StatefulWidget {
  const BudgetScreen({super.key, required this.auth, this.month});
  final AuthRepository auth;

  /// `YYYY-MM`, the current month when null.
  final String? month;

  @override
  State<BudgetScreen> createState() => _BudgetScreenState();
}

class _BudgetScreenState extends State<BudgetScreen> {
  late final _repository = BudgetRepository(widget.auth);
  late String _month = widget.month ?? currentMonthParam();
  late Future<BudgetOverview> _future = _repository.overview(month: _month);

  void _load([String? month]) {
    setState(() {
      _month = month ?? _month;
      _future = _repository.overview(month: _month);
    });
  }

  Future<void> _edit(BudgetOverview budget) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => BudgetEditorScreen(auth: widget.auth, budget: budget),
      ),
    );
    if (saved == true && mounted) _load(currentMonthParam());
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<BudgetOverview>(
    future: _future,
    builder: (context, snapshot) {
      final budget = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      final canEdit = budget?.plan != null && _repository.canWrite;
      return Scaffold(
        backgroundColor: AppColors.paper,
        appBar: AppBar(
          title: const Text('Anggaran'),
          backgroundColor: AppColors.paper,
          actions: [
            if (canEdit)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  onPressed: () => _edit(budget!),
                  child: const Text('Ubah'),
                ),
              ),
          ],
        ),
        body: _body(snapshot, budget),
      );
    },
  );

  Widget _body(AsyncSnapshot<BudgetOverview> snapshot, BudgetOverview? budget) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const DataStateView(
        icon: Icons.savings_outlined,
        title: 'Memuat anggaran',
        message: 'Menghitung pengeluaran bulan ini.',
        loading: true,
      );
    }
    if (budget == null) {
      return DataStateView(
        icon: Icons.cloud_off_outlined,
        title: 'Anggaran belum dapat dimuat',
        message: describeAuthError(snapshot.error!),
        actionLabel: 'Coba lagi',
        onAction: _load,
      );
    }
    final plan = budget.plan;
    if (plan == null) {
      return DataStateView(
        icon: Icons.savings_outlined,
        title: 'Belum ada anggaran',
        message: _repository.canWrite
            ? 'Tentukan batas belanja rumah sebulan, lalu bagi ke pos seperti makan, transportasi, dan tagihan.'
            : 'Minta pemilik rumah untuk membuat anggaran bulanan.',
        actionLabel: _repository.canWrite ? 'Buat anggaran' : null,
        onAction: _repository.canWrite ? () => _edit(budget) : null,
      );
    }
    return RefreshIndicator(
      color: AppColors.forest,
      onRefresh: () async {
        _load();
        await _future.then<void>((_) {}, onError: (Object _) {});
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 36),
        children: [
          _MonthStepper(
            month: _month,
            onStep: (step) => _load(stepMonthParam(_month, step)),
          ),
          const SizedBox(height: 8),
          _Total(budget: budget, plan: plan),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => WeeklyReviewScreen(auth: widget.auth),
              ),
            ),
            icon: const Icon(Icons.event_note_outlined, size: 20),
            label: const Text('Evaluasi mingguan'),
          ),
          const SizedBox(height: 28),
          Text('Pos anggaran', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          for (final pot in plan.pots) _PotRow(budget: budget, pot: pot),
        ],
      ),
    );
  }
}

class _MonthStepper extends StatelessWidget {
  const _MonthStepper({required this.month, required this.onStep});
  final String month;
  final ValueChanged<int> onStep;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconButton(
        tooltip: 'Bulan sebelumnya',
        onPressed: () => onStep(-1),
        icon: const Icon(Icons.chevron_left),
      ),
      Expanded(
        child: Text(
          formatMonthLabel(month),
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
        ),
      ),
      IconButton(
        tooltip: 'Bulan berikutnya',
        onPressed: month == currentMonthParam() ? null : () => onStep(1),
        icon: const Icon(Icons.chevron_right),
      ),
    ],
  );
}

class _Total extends StatelessWidget {
  const _Total({required this.budget, required this.plan});
  final BudgetOverview budget;
  final BudgetPlan plan;

  @override
  Widget build(BuildContext context) {
    final over = plan.remainingAtomic < 0;
    final level = budgetLevel(
      plan.spentAtomic,
      plan.limitAtomic,
      budget.nearPercent,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          over ? 'Lewat dari batas' : 'Sisa anggaran',
          style: const TextStyle(color: AppColors.mutedInk),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            budget.money(plan.remainingAtomic.abs()).format(),
            style: TextStyle(
              fontSize: 36,
              height: 1.25,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: over ? AppColors.deepClay : FinanceColors.slate,
              fontFeatures: tabularNumbers,
            ),
          ),
        ),
        const SizedBox(height: 10),
        BudgetBar(
          spent: plan.spentAtomic,
          limit: plan.limitAtomic,
          level: level,
          elapsed: monthElapsed(budget),
          height: 12,
        ),
        const SizedBox(height: 8),
        Text(
          'Terpakai ${budget.money(plan.spentAtomic).format()} '
          'dari ${budget.money(plan.limitAtomic).format()}',
          style: const TextStyle(fontFeatures: tabularNumbers),
        ),
        if (plan.daysLeft > 0)
          Text(
            over
                ? 'Masih ${daysLeftLabel(plan.daysLeft)}. Tunda belanja yang bisa menunggu.'
                : 'Maksimal ${budget.money(plan.remainingAtomic ~/ plan.daysLeft).format()} '
                      'per hari, ${daysLeftLabel(plan.daysLeft)}.',
            style: const TextStyle(color: AppColors.mutedInk),
          ),
      ],
    );
  }
}

class _PotRow extends StatefulWidget {
  const _PotRow({required this.budget, required this.pot});
  final BudgetOverview budget;
  final BudgetPot pot;

  @override
  State<_PotRow> createState() => _PotRowState();
}

class _PotRowState extends State<_PotRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final pot = widget.pot;
    final budget = widget.budget;
    final level = budget.level(pot);
    final left = pot.limitAtomic - pot.spentAtomic;
    final status = pot.kind == PotKind.goal
        ? (left <= 0
              ? 'Target tercapai'
              : 'Kurang ${budget.money(left).format()}')
        : left < 0
        ? 'Lewat ${budget.money(-left).format()}'
        : left == 0
        ? 'Habis'
        : 'Sisa ${budget.money(left).format()}';
    final spentIn = [
      for (final category in pot.categories)
        if (category.spentAtomic != 0) category,
    ]..sort((a, b) => b.spentAtomic.compareTo(a.spentAtomic));
    final canOpen = spentIn.isNotEmpty || pot.uncategorizedAtomic != 0;
    return DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: canOpen,
            expanded: canOpen ? _open : null,
            child: InkWell(
              onTap: canOpen ? () => setState(() => _open = !_open) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: NameAndAmount(
                            name: Text(
                              pot.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                            amount: Text(
                              budget.money(pot.spentAtomic).format(),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: FinanceColors.slate,
                                fontFeatures: tabularNumbers,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        AnimatedRotation(
                          turns: _open ? 0.5 : 0,
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 160),
                          child: Icon(
                            Icons.expand_more,
                            size: 20,
                            color: canOpen
                                ? AppColors.mutedInk
                                : Colors.transparent,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    BudgetBar(
                      spent: pot.spentAtomic,
                      limit: pot.limitAtomic,
                      level: level,
                      elapsed: pot.kind == PotKind.monthly
                          ? null
                          : monthElapsed(budget),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 10,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (level != BudgetLevel.ok) ...[
                              const Icon(
                                Icons.error_outline,
                                size: 16,
                                color: AppColors.deepClay,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: Text(
                                status,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: level == BudgetLevel.ok
                                      ? AppColors.forest
                                      : AppColors.deepClay,
                                  fontFeatures: tabularNumbers,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'dari ${pot.kind == PotKind.goal ? 'target ' : ''}${budget.money(pot.limitAtomic).format()}'
                          '${pot.kind == PotKind.monthly ? ', dibayar bulanan' : ''}',
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.mutedInk,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            alignment: Alignment.topCenter,
            child: !_open
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Column(
                      children: [
                        for (final category in spentIn)
                          _part(category.name, category.spentAtomic),
                        if (pot.uncategorizedAtomic != 0)
                          _part('Belum berkategori', pot.uncategorizedAtomic),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _part(String name, int spent) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 5, 24, 5),
    child: NameAndAmount(
      name: Text(name, style: const TextStyle(color: AppColors.mutedInk)),
      amount: Text(
        widget.budget.money(spent).format(),
        style: const TextStyle(fontFeatures: tabularNumbers),
      ),
    ),
  );
}
