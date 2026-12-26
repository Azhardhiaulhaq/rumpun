import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api/auth_repository.dart';
import '../finance/finance_tokens.dart';
import '../main.dart';
import '../pantry/pantry_repository.dart' show isoDate, today;
import '../tunas/tunas.dart';
import 'budget_card.dart';
import 'budget_repository.dart';
import 'weekly_export.dart';

/// Writes [bytes] to a file named [name] and hands it to the system share
/// sheet. Tests replace it because neither step has a platform there.
typedef ShareFile =
    Future<void> Function(String name, String mimeType, List<int> bytes);

Future<void> shareFile(String name, String mimeType, List<int> bytes) async {
  final file = File('${(await getTemporaryDirectory()).path}/$name');
  await file.writeAsBytes(bytes, flush: true);
  await SharePlus.instance.share(
    ShareParams(files: [XFile(file.path, mimeType: mimeType)]),
  );
}

/// One week looked back on: what went well, what went wrong, what to watch.
class WeeklyReviewScreen extends StatefulWidget {
  const WeeklyReviewScreen({
    super.key,
    required this.auth,
    this.week,
    this.share = shareFile,
  });

  final AuthRepository auth;

  /// Any day in the week to open. Defaults to the last finished week while
  /// the running one is only a day or two old and says little.
  final DateTime? week;
  final ShareFile share;

  @override
  State<WeeklyReviewScreen> createState() => _WeeklyReviewScreenState();
}

class _WeeklyReviewScreenState extends State<WeeklyReviewScreen> {
  late final _repository = BudgetRepository(widget.auth);
  late DateTime _day = widget.week ?? _defaultWeek();
  late Future<WeeklyReview> _future = _repository.week(_day);
  bool _exporting = false;

  static DateTime _defaultWeek() {
    final now = today();
    return now.weekday <= DateTime.tuesday ? _plusDays(now, -7) : now;
  }

  static DateTime _plusDays(DateTime day, int days) =>
      DateTime(day.year, day.month, day.day + days);

  void _load([DateTime? day]) => setState(() {
    _day = day ?? _day;
    _future = _repository.week(_day);
  });

  Future<void> _export(WeeklyReview review) async {
    final format = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 18, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Ekspor evaluasi ${review.label}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(
                Icons.picture_as_pdf_outlined,
                color: AppColors.forest,
              ),
              title: const Text('PDF'),
              subtitle: const Text('Satu laporan untuk dibaca bersama'),
              onTap: () => Navigator.pop(context, 'pdf'),
            ),
            ListTile(
              leading: const Icon(
                Icons.table_chart_outlined,
                color: AppColors.forest,
              ),
              title: const Text('CSV'),
              subtitle: const Text('Angka per pos untuk Excel atau Sheets'),
              onTap: () => Navigator.pop(context, 'csv'),
            ),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    setState(() => _exporting = true);
    final name = 'rumpun-evaluasi-${isoDate(review.start)}';
    try {
      if (format == 'pdf') {
        final bytes = await weeklyReviewPdf(
          review,
          household: widget.auth.session?.household?.name ?? 'Rumpun',
        );
        await widget.share('$name.pdf', 'application/pdf', bytes);
      } else {
        await widget.share('$name.csv', 'text/csv', weeklyReviewCsv(review));
      }
    } catch (error) {
      debugPrint('Weekly export failed: ${error.runtimeType}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Laporan belum bisa dibuat. Coba lagi.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<WeeklyReview>(
    future: _future,
    builder: (context, snapshot) {
      final review = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      return Scaffold(
        backgroundColor: AppColors.surface,
        appBar: AppBar(
          title: const Text('Evaluasi mingguan'),
          backgroundColor: AppColors.surface,
          actions: [
            if (review != null)
              IconButton(
                tooltip: 'Ekspor laporan',
                onPressed: _exporting ? null : () => _export(review),
                icon: const Icon(Icons.ios_share),
              ),
            const SizedBox(width: 8),
          ],
        ),
        body: _body(snapshot, review),
      );
    },
  );

  Widget _body(AsyncSnapshot<WeeklyReview> snapshot, WeeklyReview? review) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const DataStateView(
        icon: Icons.event_note_outlined,
        title: 'Menyusun evaluasi',
        message: 'Membandingkan belanja minggu ini dengan jatahnya.',
        loading: true,
      );
    }
    if (review == null) {
      final error = snapshot.error!;
      return DataStateView(
        icon: Icons.cloud_off_outlined,
        title: 'Evaluasi belum dapat dimuat',
        message: describeAuthError(error),
        actionLabel: 'Coba lagi',
        onAction: _load,
      );
    }
    return RefreshIndicator(
      color: AppColors.forest,
      onRefresh: () async {
        _load();
        await _future.then<void>((_) {}, onError: (Object _) {});
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 36),
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Minggu sebelumnya',
                onPressed: () => _load(_plusDays(review.start, -7)),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      review.label,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    if (!review.complete)
                      const Text(
                        'Minggu berjalan',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.mutedInk,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Minggu berikutnya',
                onPressed: review.hasNext
                    ? () => _load(_plusDays(review.start, 7))
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _Verdict(review: review),
          const SizedBox(height: 24),
          DailySpendChart(review: review),
          _Findings(
            title: 'Yang berjalan baik',
            icon: Icons.check_circle_outline,
            color: AppColors.forest,
            findings: review.wentWell,
            empty: 'Belum ada yang menonjol minggu ini.',
          ),
          _Findings(
            title: 'Yang meleset',
            icon: Icons.error_outline,
            color: AppColors.deepClay,
            findings: review.wentWrong,
            empty: 'Tidak ada pos yang melewati jatah.',
          ),
          if (review.watch.isNotEmpty)
            _Findings(
              title: 'Yang perlu dijaga',
              icon: Icons.visibility_outlined,
              color: FinanceColors.slate,
              findings: review.watch,
            ),
          const SizedBox(height: 28),
          _Pots(review: review),
          if (review.topTransactions.isNotEmpty) ...[
            const SizedBox(height: 28),
            _TopTransactions(review: review),
          ],
          if (review.otherCurrencies.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              'Belum termasuk belanja dalam mata uang lain: '
              '${review.otherCurrencies.map((money) => money.format()).join(', ')}.',
              style: const TextStyle(color: AppColors.mutedInk, fontSize: 13),
            ),
          ],
          const SizedBox(height: 20),
          const Text(
            'Jatah mingguan dihitung dari anggaran yang berlaku sekarang, dibagi rata per hari.',
            style: TextStyle(color: AppColors.mutedInk, fontSize: 13),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _exporting ? null : () => _export(review),
            icon: const Icon(Icons.ios_share, size: 20),
            label: Text(_exporting ? 'Menyiapkan...' : 'Ekspor laporan'),
          ),
        ],
      ),
    );
  }
}

class _Verdict extends StatelessWidget {
  const _Verdict({required this.review});
  final WeeklyReview review;

  @override
  Widget build(BuildContext context) {
    final good = review.verdict == 'good';
    final previous = review.previousAtomic;
    final usual = review.usualAtomic;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: good ? FinanceColors.sage : FinanceColors.warmClaySurface,
        borderRadius: BorderRadius.circular(AppRadius.container),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  review.headline,
                  style: const TextStyle(
                    fontSize: 19,
                    height: 1.3,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Tunas(size: 72, mood: good ? TunasMood.wave : TunasMood.puzzled),
            ],
          ),
          const SizedBox(height: 14),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: review.money(review.spentAtomic).format(),
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    color: FinanceColors.slate,
                  ),
                ),
                TextSpan(
                  text:
                      '  dari jatah ${review.money(review.shareAtomic).format()}'
                          .replaceAll('Rp ', 'Rp\u00a0'),
                ),
              ],
            ),
            style: const TextStyle(fontFeatures: tabularNumbers),
          ),
          const SizedBox(height: 8),
          BudgetBar(
            spent: review.spentAtomic,
            limit: review.shareAtomic,
            level: review.spentAtomic > review.shareAtomic
                ? BudgetLevel.over
                : BudgetLevel.ok,
            height: 10,
            track: Colors.white,
          ),
          if (previous != null || usual != null) ...[
            const SizedBox(height: 10),
            Text(
              [
                if (previous != null)
                  'Minggu sebelumnya ${review.money(previous).format()}',
                if (usual != null)
                  'biasanya sekitar ${review.money(usual).format()}',
              ].join(', '),
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                fontFeatures: tabularNumbers,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Spending per day against an even daily share. Tap a day to read it.
class DailySpendChart extends StatefulWidget {
  const DailySpendChart({super.key, required this.review});
  final WeeklyReview review;

  @override
  State<DailySpendChart> createState() => _DailySpendChartState();
}

class _DailySpendChartState extends State<DailySpendChart> {
  int? _selected;

  @override
  void didUpdateWidget(DailySpendChart old) {
    super.didUpdateWidget(old);
    if (old.review.start != widget.review.start) _selected = null;
  }

  @override
  Widget build(BuildContext context) {
    final review = widget.review;
    final days = review.days;
    final share = review.dailyShareAtomic;
    final highest = days.fold(0, (top, day) => math.max(top, day.spentAtomic));
    final peak = math.max(highest, share);
    final busiest = highest == 0
        ? null
        : days.indexWhere((day) => day.spentAtomic == highest);
    final shown = _selected ?? busiest;
    const plot = 132.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Belanja per hari', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 2),
        Text(
          shown == null
              ? 'Belum ada pengeluaran minggu ini.'
              : '${formatShortDate(days[shown].date)}: '
                    '${review.money(days[shown].spentAtomic).format()}',
          style: const TextStyle(
            color: AppColors.mutedInk,
            fontFeatures: tabularNumbers,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: plot,
          child: Stack(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < days.length; i++)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: shown == i,
                        label:
                            '${formatShortDate(days[i].date)}, '
                            '${days[i].future ? 'belum tiba' : review.money(days[i].spentAtomic).format()}',
                        excludeSemantics: true,
                        onTap: () => setState(() => _selected = i),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() => _selected = i),
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: FractionallySizedBox(
                              widthFactor: 0.56,
                              child: Container(
                                height: days[i].spentAtomic <= 0
                                    ? 2
                                    : math.max(
                                        4,
                                        plot * days[i].spentAtomic / peak,
                                      ),
                                decoration: BoxDecoration(
                                  color: days[i].spentAtomic <= 0
                                      ? AppColors.hairline
                                      : shown == i
                                      ? AppColors.forest
                                      : AppColors.moss,
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(4),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (peak > 0)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: plot * share / peak - 1,
                  child: const IgnorePointer(
                    child: ColoredBox(
                      color: AppColors.ink,
                      child: SizedBox(height: 1.5),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        ExcludeSemantics(
          child: Row(
            children: [
              for (var i = 0; i < days.length; i++)
                Expanded(
                  child: Text(
                    days[i].label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: shown == i
                          ? FontWeight.w700
                          : FontWeight.w400,
                      color: shown == i ? AppColors.ink : AppColors.mutedInk,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            const ColoredBox(
              color: AppColors.ink,
              child: SizedBox(width: 18, height: 1.5),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Jatah rata-rata ${review.money(share).format()} per hari',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.mutedInk,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Findings extends StatelessWidget {
  const _Findings({
    required this.title,
    required this.icon,
    required this.color,
    required this.findings,
    this.empty,
  });

  final String title;
  final IconData icon;
  final Color color;
  final List<ReviewFinding> findings;
  final String? empty;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 28),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(color: color),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (findings.isEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 30, top: 4),
            child: Text(
              empty ?? '',
              style: const TextStyle(color: AppColors.mutedInk),
            ),
          ),
        for (final finding in findings)
          Padding(
            padding: const EdgeInsets.fromLTRB(30, 6, 0, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  finding.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  finding.detail,
                  style: const TextStyle(
                    color: AppColors.mutedInk,
                    height: 1.45,
                    fontFeatures: tabularNumbers,
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

class _Pots extends StatelessWidget {
  const _Pots({required this.review});
  final WeeklyReview review;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Per pos', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 4),
      for (final pot in review.pots)
        Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.hairline)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NameAndAmount(
                name: Text(
                  pot.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                amount: Text(
                  review.money(pot.spentAtomic).format(),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: FinanceColors.slate,
                    fontFeatures: tabularNumbers,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: pot.statusLabel,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: pot.flagged
                            ? AppColors.deepClay
                            : AppColors.forest,
                      ),
                    ),
                    TextSpan(
                      text:
                          ', ${switch (pot.kind) {
                                    PotKind.daily => 'jatah ${review.money(pot.shareAtomic).format()}',
                                    PotKind.monthly => 'dibayar bulanan',
                                    PotKind.goal => 'target bulanan',
                                  }}. Bulan ini ${review.money(pot.monthSpentAtomic).compact} '
                                  'dari ${review.money(pot.monthLimitAtomic).compact}.'
                              .replaceAll('Rp ', 'Rp\u00a0'),
                    ),
                  ],
                ),
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: AppColors.mutedInk,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class _TopTransactions extends StatelessWidget {
  const _TopTransactions({required this.review});
  final WeeklyReview review;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Belanja terbesar', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 4),
      for (final entry in review.topTransactions)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(entry.description),
                    Text(
                      '${formatShortDate(entry.date)}, ${entry.potName}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.mutedInk,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                review.money(entry.amountAtomic).format(),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: FinanceColors.slate,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ],
          ),
        ),
    ],
  );
}
