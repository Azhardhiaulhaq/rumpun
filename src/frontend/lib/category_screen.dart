import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'api/auth_repository.dart';
import 'api/models.dart';
import 'finance/finance_tokens.dart';
import 'main.dart';

class _CategoryPageData {
  const _CategoryPageData(this.spending, this.allCategories);
  final MonthlySpending spending;
  final List<SpendingCategory> allCategories;
}

class CategoryScreen extends StatefulWidget {
  const CategoryScreen({super.key, required this.auth});
  final AuthRepository auth;
  @override
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  late Future<_CategoryPageData> _future = _load();
  String _tab = 'expense'; // expense | income

  bool get canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(widget.auth.session?.household?.role);

  Future<_CategoryPageData> _load() async {
    final res = await Future.wait<Object>([
      widget.auth.monthlySpending(),
      widget.auth.categories(),
    ]);
    return _CategoryPageData(
      res[0] as MonthlySpending,
      res[1] as List<SpendingCategory>,
    );
  }

  void reload() {
    final next = _load();
    setState(() {
      _future = next;
    });
  }

  Future<void> _openEditor({
    SpendingCategory? category,
    required List<SpendingCategory> allCategories,
  }) async {
    final name = TextEditingController(text: category?.name ?? '');
    final currency = widget.auth.session?.household?.baseCurrency ?? 'IDR';
    final minorUnit = defaultMinorUnit(currency);
    final budget = TextEditingController(
      text: category?.budgetAtomic == null
          ? ''
          : Money(
              atomic: category!.budgetAtomic!,
              currency: currency,
              minorUnit: minorUnit,
            ).format().replaceFirst(RegExp(r'^\S+\s+'), ''),
    );
    var type = category?.type ?? _tab;
    String? error;
    var saving = false;

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, update) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            22,
            22,
            22,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                category == null ? 'Tambah kategori' : 'Ubah kategori',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: name,
                maxLength: 100,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Nama kategori',
                  counterText: '',
                ),
              ),
              if (category == null) ...[
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'expense', label: Text('Pengeluaran')),
                    ButtonSegment(value: 'income', label: Text('Pemasukan')),
                  ],
                  selected: {type},
                  onSelectionChanged: (v) => update(() => type = v.first),
                ),
              ],
              if (type == 'expense') ...[
                const SizedBox(height: 14),
                TextField(
                  controller: budget,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: minorUnit == 0
                      ? const [ThousandsFormatter()]
                      : null,
                  decoration: InputDecoration(
                    labelText: 'Anggaran bulanan (opsional)',
                    prefixText: '${currency == 'IDR' ? 'Rp' : currency} ',
                    helperText: 'Kosongkan untuk tanpa batas anggaran.',
                    helperMaxLines: 2,
                  ),
                ),
              ],
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: const TextStyle(color: AppColors.deepClay),
                  ),
                ),
              const SizedBox(height: 18),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
                onPressed: saving
                    ? null
                    : () async {
                        final trimmedName = name.text.trim();
                        final amount = budget.text.trim().isEmpty
                            ? null
                            : parseMoneyInput(budget.text, minorUnit);
                        if (trimmedName.isEmpty ||
                            (budget.text.trim().isNotEmpty &&
                                (amount == null || amount <= 0))) {
                          update(
                            () => error = 'Isi nama dan anggaran yang benar.',
                          );
                          return;
                        }
                        update(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          if (category == null) {
                            await widget.auth.createCategory(
                              name: trimmedName,
                              type: type,
                              budgetAtomic: type == 'expense' ? amount : null,
                            );
                          } else {
                            await widget.auth.updateCategory(
                              id: category.id,
                              name: trimmedName,
                              budgetAtomic: type == 'expense' ? amount : null,
                              updateBudget: type == 'expense',
                            );
                          }
                          if (sheetContext.mounted) {
                            Navigator.pop(sheetContext, true);
                          }
                        } catch (e) {
                          update(() {
                            saving = false;
                            error = describeAuthError(e);
                          });
                        }
                      },
                child: Text(saving ? 'Menyimpan...' : 'Simpan kategori'),
              ),
              if (category != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.deepClay,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: saving
                      ? null
                      : () async {
                          final deleted = await _confirmDeleteCategory(
                            sheetContext,
                            category: category,
                            allCategories: allCategories,
                          );
                          if (deleted && sheetContext.mounted) {
                            Navigator.pop(sheetContext, true);
                          }
                        },
                  icon: const Icon(Icons.delete_outline, size: 19),
                  label: const Text('Hapus kategori'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (saved == true) reload();
  }

  Future<bool> _confirmDeleteCategory(
    BuildContext sheetContext, {
    required SpendingCategory category,
    required List<SpendingCategory> allCategories,
  }) async {
    final peers = allCategories
        .where((c) => c.type == category.type && c.id != category.id)
        .toList();
    final needsReassign = category.transactionCount > 0;
    if (needsReassign && peers.isEmpty) {
      await showDialog<void>(
        context: sheetContext,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: const Text('Belum bisa dihapus'),
          content: const Text(
            'Kategori ini masih dipakai transaksi dan tidak ada kategori lain dengan jenis sama untuk menampung transaksinya. Buat satu kategori baru dulu.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Mengerti'),
            ),
          ],
        ),
      );
      return false;
    }

    String? targetId = peers
        .where((c) => c.name == 'Lain-lain' || c.name == 'General income')
        .firstOrNull
        ?.id ??
        peers.firstOrNull?.id;
    String? dialogError;
    var deleting = false;

    final confirmed = await showDialog<bool>(
      context: sheetContext,
      builder: (ctx) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: Text('Hapus "${category.name}"?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                needsReassign
                    ? 'Ada ${category.transactionCount} transaksi di kategori ini. Pilih kategori pengganti agar catatan tidak hilang.'
                    : 'Kategori ini belum dipakai transaksi dan akan dihapus permanen.',
              ),
              if (needsReassign) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: targetId,
                  decoration: const InputDecoration(
                    labelText: 'Pindahkan transaksi ke',
                  ),
                  items: [
                    for (final peer in peers)
                      DropdownMenuItem(value: peer.id, child: Text(peer.name)),
                  ],
                  onChanged: (v) => update(() => targetId = v),
                ),
              ],
              if (dialogError != null) ...[
                const SizedBox(height: 10),
                Text(
                  dialogError!,
                  style: const TextStyle(color: AppColors.deepClay),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: deleting ? null : () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
              onPressed: deleting
                  ? null
                  : () async {
                      update(() {
                        deleting = true;
                        dialogError = null;
                      });
                      try {
                        await widget.auth.deleteCategory(
                          id: category.id,
                          reassignTo: needsReassign ? targetId : null,
                        );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        update(() {
                          deleting = false;
                          dialogError = describeAuthError(e);
                        });
                      }
                    },
              child: Text(deleting ? 'Menghapus...' : 'Hapus'),
            ),
          ],
        ),
      ),
    );
    return confirmed == true;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.paper,
    appBar: AppBar(
      title: const Text('Kategori & anggaran'),
      backgroundColor: AppColors.paper,
    ),
    body: FutureBuilder<_CategoryPageData>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const DataStateView(
            icon: Icons.pie_chart_outline,
            title: 'Memuat kategori',
            message: 'Menghitung pengeluaran bulan ini dan daftar kategori.',
            loading: true,
          );
        }
        if (snapshot.hasError) {
          return DataStateView(
            icon: Icons.cloud_off_outlined,
            title: 'Kategori belum dapat dimuat',
            message: describeAuthError(snapshot.error!),
            actionLabel: 'Coba lagi',
            onAction: reload,
          );
        }
        final data = snapshot.data!;
        final report = data.spending;
        final spentById = {for (final item in report.items) item.id: item};
        final visibleCategories =
            data.allCategories.where((c) => c.type == _tab).toList();

        return RefreshIndicator(
          color: AppColors.forest,
          onRefresh: () async {
            reload();
            await _future.then<void>((_) {}, onError: (Object _) {});
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
            children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Row(
                  children: [
                    for (final (value, label) in const [
                      ('expense', 'Pengeluaran'),
                      ('income', 'Pemasukan'),
                    ])
                      Expanded(
                        child: Material(
                          color: _tab == value
                              ? FinanceColors.sage
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => setState(() => _tab = value),
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              alignment: Alignment.center,
                              child: Text(
                                label,
                                style: TextStyle(
                                  fontWeight: _tab == value
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: _tab == value
                                      ? AppColors.forest
                                      : AppColors.mutedInk,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _tab == 'expense'
                    ? 'Anggaran bulan ${report.month}'
                    : 'Kategori pemasukan',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 4),
              Text(
                _tab == 'expense'
                    ? 'Ketuk kategori untuk ubah nama, atur anggaran, atau hapus.'
                    : 'Ketuk kategori untuk mengubah nama atau menghapus.',
                style: const TextStyle(color: AppColors.mutedInk),
              ),
              if (canWrite) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: FinanceColors.apricot,
                    foregroundColor: AppColors.deepClay,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () =>
                      _openEditor(allCategories: data.allCategories),
                  icon: const Icon(Icons.add),
                  label: const Text(
                    'Tambah kategori',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              if (visibleCategories.isEmpty)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: const Text(
                    'Belum ada kategori untuk jenis ini. Tambahkan satu untuk mulai mengelompokkan transaksi.',
                    style: TextStyle(color: AppColors.mutedInk),
                  ),
                )
              else
                for (final c in visibleCategories) ...[
                  _CategoryRowCard(
                    category: c,
                    spentAtomic: spentById[c.id]?.spentAtomic ?? 0,
                    currency: report.currency,
                    minorUnit: report.minorUnit,
                    canWrite: canWrite,
                    onTap: canWrite
                        ? () => _openEditor(
                            category: c,
                            allCategories: data.allCategories,
                          )
                        : null,
                  ),
                  const SizedBox(height: 10),
                ],
            ],
          ),
        );
      },
    ),
  );
}

class _CategoryRowCard extends StatelessWidget {
  const _CategoryRowCard({
    required this.category,
    required this.spentAtomic,
    required this.currency,
    required this.minorUnit,
    required this.canWrite,
    this.onTap,
  });

  final SpendingCategory category;
  final int spentAtomic;
  final String currency;
  final int minorUnit;
  final bool canWrite;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = category;
    final spentMoney = Money(
      atomic: spentAtomic,
      currency: currency,
      minorUnit: minorUnit,
    );
    final budgetMoney = c.budgetAtomic == null
        ? null
        : Money(
            atomic: c.budgetAtomic!,
            currency: currency,
            minorUnit: minorUnit,
          );

    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.hairline),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${c.transactionCount} transaksi',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (canWrite)
                    const Icon(
                      Icons.edit_outlined,
                      size: 19,
                      color: AppColors.forest,
                    ),
                ],
              ),
              if (c.type == 'expense') ...[
                const SizedBox(height: 8),
                Text(
                  '${spentMoney.format()} / ${budgetMoney?.format() ?? 'Tanpa anggaran'}',
                  style: const TextStyle(
                    fontSize: 13.5,
                    color: FinanceColors.slate,
                    fontWeight: FontWeight.w600,
                    fontFeatures: tabularNumbers,
                  ),
                ),
                if (c.budgetAtomic != null) ...[
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: (spentAtomic / c.budgetAtomic!).clamp(0.0, 1.0),
                      minHeight: 7,
                      color: spentAtomic >= c.budgetAtomic! * 0.9
                          ? AppColors.clay
                          : AppColors.forest,
                      backgroundColor: AppColors.paper,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    spentAtomic > c.budgetAtomic!
                        ? 'Melebihi anggaran'
                        : spentAtomic >= c.budgetAtomic! * 0.9
                            ? 'Hampir mencapai batas'
                            : 'Masih dalam anggaran',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: spentAtomic >= c.budgetAtomic! * 0.9
                          ? AppColors.deepClay
                          : AppColors.forest,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class CategoryPieSection extends StatelessWidget {
  const CategoryPieSection({
    super.key,
    required this.future,
    required this.onRetry,
    this.onSelectCategory,
  });
  final Future<MonthlySpending>? future;
  final VoidCallback onRetry;
  final ValueChanged<String>? onSelectCategory;

  @override
  Widget build(BuildContext context) => FutureBuilder<MonthlySpending>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) {
        return const Padding(
          padding: EdgeInsets.all(20),
          child: Text('Memuat pengeluaran per kategori...'),
        );
      }
      if (snapshot.hasError) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(describeAuthError(snapshot.error!)),
            TextButton(onPressed: onRetry, child: const Text('Coba lagi')),
          ],
        );
      }
      final data = snapshot.data!;
      final items = data.items.where((c) => c.spentAtomic > 0).toList()
        ..sort((a, b) => b.spentAtomic.compareTo(a.spentAtomic));
      final total = items.fold<int>(0, (sum, c) => sum + c.spentAtomic);
      const palette = [
        AppColors.forest,
        AppColors.clay,
        FinanceColors.slate,
        AppColors.moss,
        AppColors.ink,
      ];
      return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pengeluaran per kategori',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 2),
            Text(
              '${data.month} · ${data.currency}',
              style: const TextStyle(color: AppColors.mutedInk, fontSize: 13),
            ),
            const SizedBox(height: 16),
            if (total == 0)
              const Text(
                'Belum ada pengeluaran bulan ini. Transaksi yang dicatat akan muncul di sini.',
                style: TextStyle(color: AppColors.mutedInk),
              )
            else ...[
              Center(
                child: Semantics(
                  label:
                      'Total pengeluaran ${Money(atomic: total, currency: data.currency, minorUnit: data.minorUnit).format()}',
                  child: SizedBox(
                    width: 184,
                    height: 184,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        CustomPaint(
                          size: const Size(184, 184),
                          painter: _DonutPainter([
                            for (final c in items) c.spentAtomic / total,
                          ], palette),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(30),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text(
                                'Total',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.mutedInk,
                                ),
                              ),
                              Text(
                                Money(
                                  atomic: total,
                                  currency: data.currency,
                                  minorUnit: data.minorUnit,
                                ).compact,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                  color: FinanceColors.slate,
                                  fontFeatures: tabularNumbers,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              for (var i = 0; i < items.length; i++)
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: onSelectCategory == null
                      ? null
                      : () => onSelectCategory!(items[i].id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 4,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: palette[i % palette.length],
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            items[i].name,
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                        ),
                        Text(
                          '${((items[i].spentAtomic / total) * 100).round()}%',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          Money(
                            atomic: items[i].spentAtomic,
                            currency: data.currency,
                            minorUnit: data.minorUnit,
                          ).format(),
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            color: FinanceColors.slate,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                        if (onSelectCategory != null) ...[
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.chevron_right,
                            size: 16,
                            color: AppColors.mutedInk,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      );
    },
  );
}

class _DonutPainter extends CustomPainter {
  const _DonutPainter(this.parts, this.colors);
  final List<double> parts;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final stroke = 26.0;
    final radius = (math.min(size.width, size.height) - stroke) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);
    var start = -math.pi / 2;
    for (var i = 0; i < parts.length; i++) {
      final sweep = parts[i] * math.pi * 2;
      canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = colors[i % colors.length]
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.butt,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.parts != parts;
}
