import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart';
import '../tunas/tunas.dart';
import 'bills_screen.dart';
import 'finance_tokens.dart';

class DebtsScreen extends StatefulWidget {
  const DebtsScreen({
    super.key,
    required this.auth,
    this.initialSubTab = 'debts',
    this.standalone = true,
    this.active = true,
  });

  final AuthRepository auth;
  final String initialSubTab;
  final bool standalone;
  final bool active;

  @override
  State<DebtsScreen> createState() => _DebtsScreenState();
}

class _DebtsScreenState extends State<DebtsScreen> {
  late Future<DebtList> _future;
  late String _subTab = widget.initialSubTab;
  String _filter = 'all'; // all | payable | receivable | settled

  bool get _canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(widget.auth.session?.household?.role);

  @override
  void initState() {
    super.initState();
    _future = widget.auth.debts();
  }

  Future<void> _reload() async {
    final next = widget.auth.debts();
    setState(() {
      _future = next;
    });
    await next.then<void>((_) {}).catchError((Object _) {});
  }

  Future<void> _openCreate() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => DebtFormSheet(auth: widget.auth),
    );
    if (saved == true && mounted) await _reload();
  }

  Future<void> _openDetail(DebtItem debt) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => DebtDetailScreen(auth: widget.auth, debtId: debt.id),
      ),
    );
    if (changed == true && mounted) await _reload();
  }

  @override
  void didUpdateWidget(covariant DebtsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _future = widget.auth.debts();
    if (oldWidget.initialSubTab != widget.initialSubTab) {
      _subTab = widget.initialSubTab;
    }
  }

  Widget _buildSubTabSwitcher() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Row(
          children: [
            for (final (value, label) in const [
              ('debts', 'Utang & Piutang'),
              ('bills', 'Tagihan rutin'),
            ])
              Expanded(
                child: Material(
                  color: _subTab == value
                      ? AppColors.forest
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => _subTab = value),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 8,
                      ),
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: _subTab == value
                              ? Colors.white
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
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_subTab == 'bills') {
      return Column(
        children: [
          if (widget.standalone) _buildSubTabSwitcher(),
          Expanded(
            child: BillsScreen(
              repository: widget.auth,
              embedded: true,
              onChanged: _reload,
            ),
          ),
        ],
      );
    }
    final baseCurrency = widget.auth.session?.household?.baseCurrency ?? 'IDR';
    return Column(
      children: [
        if (widget.standalone) _buildSubTabSwitcher(),
        Expanded(
          child: FutureBuilder<DebtList>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasData) {
                return const DataStateView(
                  icon: Icons.handshake_outlined,
                  title: 'Memuat catatan utang',
                  message: 'Mengambil daftar utang dan piutang rumah tangga.',
                  loading: true,
                );
              }
              if (snapshot.hasError) {
                return DataStateView(
                  icon: Icons.cloud_off_outlined,
                  title: 'Utang belum dapat dimuat',
                  message: describeAuthError(snapshot.error!),
                  actionLabel: 'Coba lagi',
                  onAction: _reload,
                );
              }

              final data = snapshot.data!;
              final payableTotal = Money(
                atomic: data.payableByCurrency[baseCurrency] ?? 0,
                currency: baseCurrency,
                minorUnit: defaultMinorUnit(baseCurrency),
              );
              final receivableTotal = Money(
                atomic: data.receivableByCurrency[baseCurrency] ?? 0,
                currency: baseCurrency,
                minorUnit: defaultMinorUnit(baseCurrency),
              );

              final filtered = data.items.where((d) {
                return switch (_filter) {
                  'payable' => d.isPayable && !d.isSettled,
                  'receivable' => !d.isPayable && !d.isSettled,
                  'settled' => d.isSettled,
                  _ => true,
                };
              }).toList();

              return RefreshIndicator(
                color: AppColors.forest,
                onRefresh: _reload,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: FinanceColors.sage,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Sisa utang',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.mutedInk,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      payableTotal.format(),
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        color: payableTotal.atomic > 0
                                            ? AppColors.deepClay
                                            : FinanceColors.slate,
                                        fontFeatures: tabularNumbers,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                width: 1,
                                height: 40,
                                color: AppColors.hairline,
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Sisa piutang',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.mutedInk,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      receivableTotal.format(),
                                      style: const TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.forest,
                                        fontFeatures: tabularNumbers,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'Dicatat terpisah dari Total aset agar saldo tabungan tetap mudah dibaca.',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.mutedInk,
                              height: 1.4,
                            ),
                          ),
                          if (_canWrite) ...[
                            const SizedBox(height: 14),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: FinanceColors.apricot,
                                foregroundColor: AppColors.deepClay,
                                minimumSize: const Size.fromHeight(48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _openCreate,
                              icon: const Icon(Icons.add, size: 20),
                              label: const Text(
                                'Tambah utang atau piutang',
                                style: TextStyle(
                                  fontFamily: 'NotoSans',
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (data.items.isNotEmpty)
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final (value, label) in const [
                            ('all', 'Semua'),
                            ('payable', 'Utang saya'),
                            ('receivable', 'Piutang'),
                            ('settled', 'Lunas'),
                          ])
                            ChoiceChip(
                              label: Text(label),
                              selected: _filter == value,
                              selectedColor: FinanceColors.sage,
                              backgroundColor: AppColors.surface,
                              side: BorderSide(
                                color: _filter == value
                                    ? AppColors.forest
                                    : AppColors.hairline,
                              ),
                              labelStyle: TextStyle(
                                color: _filter == value
                                    ? AppColors.forest
                                    : AppColors.ink,
                                fontWeight: _filter == value
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                              onSelected: (_) =>
                                  setState(() => _filter = value),
                            ),
                        ],
                      ),
                    const SizedBox(height: 14),
                    if (data.items.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: AppColors.hairline),
                        ),
                        child: Column(
                          children: [
                            const Tunas(size: 84, mood: TunasMood.wave),
                            const SizedBox(height: 10),
                            const Text(
                              'Belum ada catatan utang',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Catat cicilan rumah, pinjaman keluarga, atau piutang agar sisa pembayaran selalu terpantau.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: AppColors.mutedInk,
                                fontSize: 13.5,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (filtered.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppColors.hairline),
                        ),
                        child: const Text(
                          'Tidak ada catatan untuk filter ini.',
                          style: TextStyle(color: AppColors.mutedInk),
                        ),
                      )
                    else
                      for (final debt in filtered) ...[
                        _DebtCard(debt: debt, onTap: () => _openDetail(debt)),
                        const SizedBox(height: 12),
                      ],
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DebtCard extends StatelessWidget {
  const _DebtCard({required this.debt, required this.onTap});

  final DebtItem debt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pct = (debt.progress * 100).toStringAsFixed(
      debt.progress > 0 && debt.progress < 0.1 ? 1 : 0,
    );
    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: AppColors.hairline),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: debt.isSettled
                          ? FinanceColors.sage
                          : debt.isPayable
                          ? FinanceColors.warmClaySurface
                          : FinanceColors.sage,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      debt.isSettled
                          ? 'Lunas'
                          : debt.isPayable
                          ? 'Utang'
                          : 'Piutang',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: debt.isSettled
                            ? AppColors.forest
                            : debt.isPayable
                            ? AppColors.deepClay
                            : AppColors.forest,
                      ),
                    ),
                  ),
                  if (debt.dueAt != null && !debt.isSettled)
                    Text(
                      'Tempo ${formatShortDate(debt.dueAt!)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.mutedInk,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.end,
                spacing: 12,
                runSpacing: 6,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        debt.name,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        debt.isPayable
                            ? 'Kepada ${debt.counterparty}'
                            : 'Dari ${debt.counterparty}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.mutedInk,
                        ),
                      ),
                    ],
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Text(
                        'Sisa',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.mutedInk,
                        ),
                      ),
                      Text(
                        debt.remaining.format(),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: debt.isSettled
                              ? AppColors.forest
                              : debt.isPayable
                              ? AppColors.deepClay
                              : FinanceColors.slate,
                          fontFeatures: tabularNumbers,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: debt.progress,
                  minHeight: 8,
                  color: debt.isSettled
                      ? AppColors.forest
                      : debt.isPayable
                      ? AppColors.clay
                      : AppColors.forest,
                  backgroundColor: AppColors.paper,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Terbayar ${debt.paid.format()} dari ${debt.principal.format()}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.mutedInk,
                        fontFeatures: tabularNumbers,
                      ),
                    ),
                  ),
                  Text(
                    '$pct%',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                      fontFeatures: tabularNumbers,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact card shown on Ringkasan when active debts exist.
class ActiveDebtsSummaryCard extends StatelessWidget {
  const ActiveDebtsSummaryCard({
    super.key,
    required this.debts,
    required this.baseCurrency,
    required this.visible,
    required this.onOpen,
  });

  final DebtList debts;
  final String baseCurrency;
  final bool visible;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final active = debts.activeItems;
    if (active.isEmpty) return const SizedBox.shrink();
    final featured = active.first;
    final totalPayable = Money(
      atomic: debts.payableByCurrency[baseCurrency] ?? 0,
      currency: baseCurrency,
      minorUnit: defaultMinorUnit(baseCurrency),
    );

    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.hairline),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.handshake_outlined,
                    size: 20,
                    color: AppColors.deepClay,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Utang & cicilan aktif',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                  Text(
                    active.length == 1 ? 'Kelola' : '${active.length} catatan',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.forest,
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppColors.forest,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          featured.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          featured.counterparty,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    visible ? featured.remaining.format() : '••••••',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                      color: AppColors.deepClay,
                      fontFeatures: tabularNumbers,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: featured.progress,
                  minHeight: 7,
                  color: AppColors.clay,
                  backgroundColor: AppColors.paper,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                visible
                    ? 'Terbayar ${featured.paid.format()} dari ${featured.principal.format()}${active.length > 1 && totalPayable.atomic > 0 ? ' · Total utang ${totalPayable.format()}' : ''}'
                    : 'Ketuk untuk melihat rincian cicilan',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.mutedInk,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DebtDetailScreen extends StatefulWidget {
  const DebtDetailScreen({super.key, required this.auth, required this.debtId});

  final AuthRepository auth;
  final String debtId;

  @override
  State<DebtDetailScreen> createState() => _DebtDetailScreenState();
}

class _DebtDetailScreenState extends State<DebtDetailScreen> {
  late Future<DebtItem> _future;
  bool _changed = false;

  bool get _canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(widget.auth.session?.household?.role);

  @override
  void initState() {
    super.initState();
    _future = widget.auth.debtDetail(widget.debtId);
  }

  Future<void> _reload() async {
    final next = widget.auth.debtDetail(widget.debtId);
    setState(() {
      _future = next;
    });
    await next.then<void>((_) {}).catchError((Object _) {});
  }

  Future<void> _recordPayment(DebtItem debt) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => DebtPaymentSheet(auth: widget.auth, debt: debt),
    );
    if (saved == true && mounted) {
      _changed = true;
      await _reload();
    }
  }

  Future<void> _editDebt(DebtItem debt) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => DebtFormSheet(auth: widget.auth, existing: debt),
    );
    if (saved == true && mounted) {
      _changed = true;
      await _reload();
    }
  }

  Future<void> _deleteDebt(DebtItem debt) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Hapus catatan utang?'),
        content: Text(
          'Catatan "${debt.name}" akan dihapus dari daftar utang. Transaksi bank di Riwayat tetap tersimpan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.auth.deleteDebt(debt.id);
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _deletePayment(DebtItem debt, DebtPaymentItem payment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Hapus catatan cicilan?'),
        content: Text(
          'Cicilan ${payment.amount.format()} akan dilepas dari utang ini. Transaksi di Riwayat tidak dihapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.auth.deleteDebtPayment(debtId: debt.id, paymentId: payment.id);
    _changed = true;
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        backgroundColor: AppColors.paper,
        appBar: AppBar(
          backgroundColor: AppColors.paper,
          title: const Text('Detail utang'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.pop(context, _changed),
          ),
        ),
        body: FutureBuilder<DebtItem>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const DataStateView(
                icon: Icons.handshake_outlined,
                title: 'Membuka rincian utang',
                message: 'Memuat riwayat pembayaran.',
                loading: true,
              );
            }
            if (snapshot.hasError) {
              return DataStateView(
                icon: Icons.cloud_off_outlined,
                title: 'Rincian belum dapat dibuka',
                message: describeAuthError(snapshot.error!),
                actionLabel: 'Coba lagi',
                onAction: _reload,
              );
            }
            final debt = snapshot.data!;
            final pct = (debt.progress * 100).toStringAsFixed(1);
            return RefreshIndicator(
              color: AppColors.forest,
              onRefresh: _reload,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: debt.isSettled
                          ? FinanceColors.sage
                          : AppColors.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    debt.name,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.headlineMedium,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    debt.isPayable
                                        ? 'Utang kepada ${debt.counterparty}'
                                        : 'Piutang dari ${debt.counterparty}',
                                    style: const TextStyle(
                                      color: AppColors.mutedInk,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (debt.isSettled)
                              const Tunas(size: 48, mood: TunasMood.wave),
                          ],
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'Sisa yang perlu dibayar',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          debt.remaining.format(),
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w700,
                            color: debt.isSettled
                                ? AppColors.forest
                                : debt.isPayable
                                ? AppColors.deepClay
                                : FinanceColors.slate,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                        const SizedBox(height: 14),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: debt.progress,
                            minHeight: 10,
                            color: debt.isSettled
                                ? AppColors.forest
                                : AppColors.clay,
                            backgroundColor: AppColors.paper,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            Text(
                              'Terbayar: ${debt.paid.format()} ($pct%)',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink,
                                fontFeatures: tabularNumbers,
                              ),
                            ),
                            Text(
                              'Pokok: ${debt.principal.format()}',
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppColors.mutedInk,
                                fontFeatures: tabularNumbers,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Mulai ${formatShortDate(debt.startedAt)}'
                          '${debt.dueAt == null ? '' : ' · Jatuh tempo ${formatShortDate(debt.dueAt!)}'}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                        if (debt.note != null && debt.note!.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            debt.note!,
                            style: const TextStyle(
                              fontSize: 13.5,
                              color: AppColors.ink,
                              height: 1.4,
                            ),
                          ),
                        ],
                        if (_canWrite) ...[
                          const SizedBox(height: 18),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.forest,
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(50),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: () => _recordPayment(debt),
                            icon: const Icon(Icons.add, size: 20),
                            label: Text(
                              debt.isPayable
                                  ? 'Catat atau hubungkan cicilan'
                                  : 'Catat pelunasan diterima',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => _editDebt(debt),
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('Ubah'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.deepClay,
                                  ),
                                  onPressed: () => _deleteDebt(debt),
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    size: 18,
                                  ),
                                  label: const Text('Hapus'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    'Riwayat pembayaran (${debt.payments.length})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  if (debt.payments.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.hairline),
                      ),
                      child: const Text(
                        'Belum ada cicilan yang dicatat. Kamu bisa mencatat pembayaran baru atau menghubungkan transaksi yang sudah ada.',
                        style: TextStyle(
                          color: AppColors.mutedInk,
                          height: 1.4,
                        ),
                      ),
                    )
                  else
                    Container(
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.hairline),
                      ),
                      child: Column(
                        children: [
                          for (var i = 0; i < debt.payments.length; i++) ...[
                            if (i > 0)
                              const Divider(
                                height: 1,
                                indent: 16,
                                endIndent: 16,
                                color: AppColors.hairline,
                              ),
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 6,
                              ),
                              title: Text(
                                debt.payments[i].note ?? 'Pembayaran cicilan',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                [
                                  formatShortDate(debt.payments[i].occurredAt),
                                  if (debt.payments[i].accountName != null)
                                    debt.payments[i].accountName!,
                                ].join(' · '),
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: AppColors.mutedInk,
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    debt.payments[i].amount.format(),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.forest,
                                      fontFeatures: tabularNumbers,
                                    ),
                                  ),
                                  if (_canWrite)
                                    IconButton(
                                      tooltip: 'Hapus cicilan',
                                      onPressed: () => _deletePayment(
                                        debt,
                                        debt.payments[i],
                                      ),
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 19,
                                        color: AppColors.mutedInk,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class DebtFormSheet extends StatefulWidget {
  const DebtFormSheet({super.key, required this.auth, this.existing});

  final AuthRepository auth;
  final DebtItem? existing;

  @override
  State<DebtFormSheet> createState() => _DebtFormSheetState();
}

class _DebtFormSheetState extends State<DebtFormSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _counterparty;
  late final TextEditingController _principal;
  late final TextEditingController _note;
  late String _direction;
  late String _currency;
  DateTime _startedAt = DateTime.now();
  DateTime? _dueAt;
  bool _saving = false;
  String? _error;
  final _key = 'debt-${DateTime.now().microsecondsSinceEpoch}';

  bool get _isEdit => widget.existing != null;
  int get _minorUnit => defaultMinorUnit(_currency);

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _currency =
        e?.principal.currency ??
        widget.auth.session?.household?.baseCurrency ??
        'IDR';
    _direction = e?.direction ?? 'payable';
    _name = TextEditingController(text: e?.name ?? '');
    _counterparty = TextEditingController(text: e?.counterparty ?? '');
    _principal = TextEditingController(
      text: e == null
          ? ''
          : e.principal.format().replaceFirst(RegExp(r'^\S+\s+'), ''),
    );
    _note = TextEditingController(text: e?.note ?? '');
    if (e != null) {
      _startedAt = e.startedAt;
      _dueAt = e.dueAt;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _counterparty.dispose();
    _principal.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !(_form.currentState?.validate() ?? false)) return;
    final amount = parseMoneyInput(_principal.text, _minorUnit);
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Isi jumlah pokok yang sah.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_isEdit) {
        await widget.auth.updateDebt(
          debtId: widget.existing!.id,
          name: _name.text.trim(),
          counterparty: _counterparty.text.trim(),
          principalAtomic: amount,
          dueAt: _dueAt,
          updateDueAt: true,
          note: _note.text.trim().isEmpty ? null : _note.text.trim(),
          updateNote: true,
        );
      } else {
        await widget.auth.createDebt(
          name: _name.text.trim(),
          counterparty: _counterparty.text.trim(),
          direction: _direction,
          principalAtomic: amount,
          currency: _currency,
          startedAt: _startedAt,
          dueAt: _dueAt,
          note: _note.text.trim().isEmpty ? null : _note.text.trim(),
          idempotencyKey: _key,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        18,
        20,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _isEdit ? 'Ubah catatan utang' : 'Tambah utang atau piutang',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 14),
              if (!_isEdit) ...[
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'payable', label: Text('Utang saya')),
                    ButtonSegment(value: 'receivable', label: Text('Piutang')),
                  ],
                  selected: {_direction},
                  onSelectionChanged: (v) =>
                      setState(() => _direction = v.first),
                ),
                const SizedBox(height: 14),
              ],
              TextFormField(
                controller: _name,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Nama pinjaman',
                  hintText: 'Contoh: Pinjaman Rumah, Cicilan Motor',
                ),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Tulis namanya.' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _counterparty,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  labelText: _direction == 'payable'
                      ? 'Pemberi pinjaman'
                      : 'Peminjam',
                  hintText: 'Contoh: Mas Faishal, Bank, Teman',
                ),
                validator: (v) => (v ?? '').trim().isEmpty
                    ? 'Tulis nama orang atau pihak.'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _principal,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: _minorUnit == 0
                    ? const [ThousandsFormatter()]
                    : null,
                decoration: InputDecoration(
                  labelText: 'Total pokok ($_currency)',
                  prefixText: '${_currency == 'IDR' ? 'Rp' : _currency} ',
                ),
                validator: (v) {
                  final parsed = parseMoneyInput(v ?? '', _minorUnit);
                  return parsed == null || parsed <= 0
                      ? 'Isi jumlah pokok yang sah.'
                      : null;
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _dueAt ?? DateTime.now(),
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (picked != null && mounted) {
                          setState(() => _dueAt = picked);
                        }
                      },
                      icon: const Icon(Icons.event_outlined, size: 18),
                      label: Text(
                        _dueAt == null
                            ? 'Jatuh tempo (opsional)'
                            : 'Tempo: ${formatShortDate(_dueAt!)}',
                      ),
                    ),
                  ),
                  if (_dueAt != null)
                    IconButton(
                      tooltip: 'Hapus jatuh tempo',
                      onPressed: () => setState(() => _dueAt = null),
                      icon: const Icon(Icons.close, size: 18),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _note,
                maxLines: 2,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Catatan (opsional)',
                  hintText: 'Contoh: Tanpa bunga, dicicil tiap bulan',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                AuthErrorNote(message: _error!),
              ],
              const SizedBox(height: 18),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  backgroundColor: AppColors.forest,
                  foregroundColor: Colors.white,
                ),
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Menyimpan...' : 'Simpan'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DebtPaymentSheet extends StatefulWidget {
  const DebtPaymentSheet({super.key, required this.auth, required this.debt});

  final AuthRepository auth;
  final DebtItem debt;

  @override
  State<DebtPaymentSheet> createState() => _DebtPaymentSheetState();
}

class _DebtPaymentSheetState extends State<DebtPaymentSheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  final _searchTx = TextEditingController();
  final _key = 'debt-pay-${DateTime.now().microsecondsSinceEpoch}';

  String _mode = 'account'; // account | link | manual
  String? _accountId;
  LedgerEntry? _linkedTx;
  DateTime _occurredAt = DateTime.now();
  bool _saving = false;
  String? _error;

  late Future<(List<LedgerAccount>, List<LedgerEntry>)> _data;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  Future<(List<LedgerAccount>, List<LedgerEntry>)> _load() async {
    final res = await Future.wait<Object>([
      widget.auth.accounts(),
      widget.auth.transactions(limit: 50),
    ]);
    final accounts = (res[0] as List<LedgerAccount>)
        .where((a) => a.currency == widget.debt.principal.currency)
        .toList();
    final txs = (res[1] as LedgerHistory).items
        .where((t) => t.amount.currency == widget.debt.principal.currency)
        .toList();
    return (accounts, txs);
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    _searchTx.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final minor = widget.debt.principal.minorUnit ?? 0;

    if (_mode == 'link') {
      if (_linkedTx == null) {
        setState(() => _error = 'Pilih transaksi yang ingin dihubungkan.');
        return;
      }
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        await widget.auth.recordDebtPayment(
          debtId: widget.debt.id,
          ledgerTransactionId: _linkedTx!.id,
          idempotencyKey: _key,
        );
        if (mounted) Navigator.pop(context, true);
      } catch (e) {
        if (mounted) {
          setState(() {
            _saving = false;
            _error = describeAuthError(e);
          });
        }
      }
      return;
    }

    final parsed = parseMoneyInput(_amount.text, minor);
    if (parsed == null || parsed <= 0) {
      setState(() => _error = 'Isi jumlah pembayaran yang sah.');
      return;
    }
    if (_mode == 'account' && _accountId == null) {
      setState(() => _error = 'Pilih akun untuk pembayaran ini.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.recordDebtPayment(
        debtId: widget.debt.id,
        amountAtomic: parsed,
        accountId: _mode == 'account' ? _accountId : null,
        occurredAt: _occurredAt,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        idempotencyKey: _key,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final debt = widget.debt;
    final minor = debt.principal.minorUnit ?? 0;
    final currency = debt.principal.currency;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        18,
        20,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: FutureBuilder<(List<LedgerAccount>, List<LedgerEntry>)>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(
                  child: CircularProgressIndicator(color: AppColors.forest),
                ),
              );
            }
            if (snapshot.hasError) {
              return AuthErrorNote(message: describeAuthError(snapshot.error!));
            }
            final (accounts, txs) = snapshot.data!;
            if (_accountId == null && accounts.isNotEmpty) {
              _accountId = accounts.first.id;
            }
            final q = _searchTx.text.trim().toLowerCase();
            final matchingTxs = txs
                .where(
                  (t) =>
                      q.isEmpty ||
                      t.description.toLowerCase().contains(q) ||
                      (t.accountName?.toLowerCase().contains(q) ?? false),
                )
                .take(15)
                .toList();

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  debt.isPayable ? 'Catat cicilan' : 'Catat pelunasan',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  '${debt.name} · Sisa ${debt.remaining.format()}',
                  style: const TextStyle(
                    color: AppColors.mutedInk,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 14),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'account', label: Text('Dari akun')),
                    ButtonSegment(value: 'link', label: Text('Hubungkan')),
                    ButtonSegment(value: 'manual', label: Text('Manual')),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (v) => setState(() {
                    _mode = v.first;
                    _error = null;
                  }),
                ),
                const SizedBox(height: 16),
                if (_mode == 'link') ...[
                  const Text(
                    'Hubungkan transaksi yang sudah tercatat di Riwayat tanpa mengurangi saldo bank dua kali.',
                    style: TextStyle(color: AppColors.mutedInk, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _searchTx,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'Cari transaksi (mis. Bayar cicilan)...',
                      prefixIcon: Icon(Icons.search, size: 20),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: matchingTxs.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              'Tidak ada transaksi yang cocok.',
                              style: TextStyle(color: AppColors.mutedInk),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: matchingTxs.length,
                            separatorBuilder: (_, _) => const Divider(
                              height: 1,
                              color: AppColors.hairline,
                            ),
                            itemBuilder: (_, idx) {
                              final tx = matchingTxs[idx];
                              final picked = _linkedTx?.id == tx.id;
                              return ListTile(
                                dense: true,
                                selected: picked,
                                selectedTileColor: FinanceColors.sage,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                title: Text(
                                  tx.description,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '${formatShortDate(tx.occurredAt)}${tx.accountName == null ? '' : ' · ${tx.accountName}'}',
                                ),
                                trailing: Text(
                                  tx.amount.format(),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: tabularNumbers,
                                  ),
                                ),
                                onTap: () => setState(() => _linkedTx = tx),
                              );
                            },
                          ),
                  ),
                ] else ...[
                  TextField(
                    controller: _amount,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: minor == 0
                        ? const [ThousandsFormatter()]
                        : null,
                    decoration: InputDecoration(
                      labelText: 'Jumlah ($currency)',
                      prefixText: '${currency == 'IDR' ? 'Rp' : currency} ',
                    ),
                  ),
                  if (_mode == 'account') ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _accountId,
                      decoration: InputDecoration(
                        labelText: debt.isPayable
                            ? 'Dibayar dari akun'
                            : 'Masuk ke akun',
                      ),
                      items: [
                        for (final a in accounts)
                          DropdownMenuItem(value: a.id, child: Text(a.name)),
                      ],
                      onChanged: (v) => setState(() => _accountId = v),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: _note,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Catatan (opsional)',
                      hintText: 'Contoh: Cicilan bulan Desember',
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _occurredAt,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 1)),
                      );
                      if (picked != null && mounted) {
                        setState(() => _occurredAt = picked);
                      }
                    },
                    icon: const Icon(Icons.calendar_today_outlined, size: 18),
                    label: Text('Tanggal: ${formatShortDate(_occurredAt)}'),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  AuthErrorNote(message: _error!),
                ],
                const SizedBox(height: 18),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    backgroundColor: AppColors.forest,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _saving ? null : _submit,
                  child: Text(
                    _saving
                        ? 'Menyimpan...'
                        : _mode == 'link'
                        ? 'Hubungkan transaksi'
                        : 'Simpan pembayaran',
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
