import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart';
import 'finance_tokens.dart';

class BillsScreen extends StatefulWidget {
  const BillsScreen({
    super.key,
    required this.repository,
    this.onChanged,
    this.embedded = false,
    this.active = true,
    this.initialMonth,
  });

  final AuthRepository repository;
  final VoidCallback? onChanged;
  final bool embedded;
  final bool active;
  final String? initialMonth;

  @override
  State<BillsScreen> createState() => _BillsScreenState();
}

class _BillsScreenState extends State<BillsScreen> {
  late String _month;
  late Future<_BillsBundle> _future;
  String? _busyBillId;

  bool get _canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(widget.repository.session?.household?.role);

  @override
  void initState() {
    super.initState();
    _month = widget.initialMonth ?? currentMonthParam();
    _future = _load();
  }

  @override
  void didUpdateWidget(BillsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialMonth != oldWidget.initialMonth ||
        widget.active && !oldWidget.active) {
      if (widget.initialMonth != oldWidget.initialMonth) {
        _month = widget.initialMonth ?? currentMonthParam();
      }
      _future = _load();
    }
  }

  Future<_BillsBundle> _load() async {
    final results = await Future.wait([
      widget.repository.bills(month: _month),
      widget.repository.accounts(),
      widget.repository.categories(),
      widget.repository.debts(status: 'active'),
    ]);
    return _BillsBundle(
      bills: results[0] as RecurringBillList,
      accounts: results[1] as List<LedgerAccount>,
      categories: results[2] as List<SpendingCategory>,
      debts: results[3] as DebtList,
    );
  }

  Future<void> _reload() async {
    final next = _load();
    setState(() {
      _future = next;
    });
    await next;
  }

  void _stepMonth(int delta) {
    setState(() {
      _month = stepMonthParam(_month, delta);
      _future = _load();
    });
  }

  Future<void> _openEditor(
    _BillsBundle bundle, {
    RecurringBillItem? existing,
  }) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => _BillFormSheet(
        repository: widget.repository,
        accounts: bundle.accounts.where((a) => !a.isArchived).toList(),
        categories: bundle.categories
            .where((c) => c.type == 'expense')
            .toList(),
        debts: bundle.debts.activeItems,
        existing: existing,
      ),
    );
    if (saved == true && mounted) {
      await _reload();
      widget.onChanged?.call();
    }
  }

  Future<void> _payBill(RecurringBillItem bill, _BillsBundle bundle) async {
    String? accountId = bill.accountId;
    if (accountId == null && bundle.accounts.isNotEmpty) {
      final picked = await showAccountPickerSheet(
        context,
        accounts: bundle.accounts
            .where((a) => !a.isArchived && a.currency == bill.amount.currency)
            .toList(),
        title: 'Bayar ${bill.name} dari akun',
      );
      if (picked == null || !mounted) return;
      accountId = picked.id;
    }
    setState(() => _busyBillId = bill.id);
    try {
      await widget.repository.payBill(
        billId: bill.id,
        month: _month,
        accountId: accountId,
      );
      if (!mounted) return;
      await _reload();
      widget.onChanged?.call();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${bill.name} ditandai sudah dibayar.')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } on NetworkException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busyBillId = null);
    }
  }

  Future<void> _unpayBill(RecurringBillItem bill) async {
    setState(() => _busyBillId = bill.id);
    try {
      await widget.repository.unpayBill(billId: bill.id, month: _month);
      if (!mounted) return;
      await _reload();
      widget.onChanged?.call();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } on NetworkException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busyBillId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_BillsBundle>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    describeAuthError(snapshot.error!),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.mutedInk),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: _reload,
                    child: const Text('Coba lagi'),
                  ),
                ],
              ),
            ),
          );
        }
        final bundle = snapshot.data!;
        final bills = bundle.bills;
        final unpaid = bills.items.where((b) => !b.isPaid).toList();
        final paid = bills.items.where((b) => b.isPaid).toList();

        return RefreshIndicator(
          onRefresh: _reload,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Bulan sebelumnya',
                    onPressed: () => _stepMonth(-1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.hairline),
                      ),
                      child: Text(
                        formatMonthLabel(_month),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Bulan berikutnya',
                    onPressed: () => _stepMonth(1),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              const SizedBox(height: 10),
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
                                'Sisa tagihan',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.mutedInk,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                bills.remaining.format(),
                                style: TextStyle(
                                  fontSize:
                                      MediaQuery.sizeOf(context).width < 370
                                      ? 16
                                      : 20,
                                  fontWeight: FontWeight.w700,
                                  color: bills.remainingAtomic > 0
                                      ? AppColors.deepClay
                                      : AppColors.forest,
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
                                'Sudah dibayar',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.mutedInk,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                bills.totalPaid.format(),
                                style: TextStyle(
                                  fontSize:
                                      MediaQuery.sizeOf(context).width < 370
                                      ? 16
                                      : 20,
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
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (bills.items.isEmpty)
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: const Column(
                    children: [
                      Icon(
                        Icons.event_repeat_outlined,
                        size: 36,
                        color: AppColors.forest,
                      ),
                      SizedBox(height: 10),
                      Text(
                        'Belum ada tagihan rutin',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: AppColors.ink,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        'Catat listrik, internet, IPL, atau target cicilan bulanan agar tidak terlewat.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.mutedInk,
                          fontSize: 13.5,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              if (unpaid.isNotEmpty) ...[
                Text(
                  'Belum dibayar (${unpaid.length})',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedInk,
                  ),
                ),
                const SizedBox(height: 8),
                for (final b in unpaid) ...[
                  _BillRowCard(
                    bill: b,
                    busy: _busyBillId == b.id,
                    canWrite: _canWrite,
                    onTap: _canWrite
                        ? () => _openEditor(bundle, existing: b)
                        : null,
                    onPay: _canWrite ? () => _payBill(b, bundle) : null,
                  ),
                  const SizedBox(height: 10),
                ],
              ],
              if (paid.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Sudah dibayar (${paid.length})',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedInk,
                  ),
                ),
                const SizedBox(height: 8),
                for (final b in paid) ...[
                  _BillRowCard(
                    bill: b,
                    busy: _busyBillId == b.id,
                    canWrite: _canWrite,
                    onTap: _canWrite
                        ? () => _openEditor(bundle, existing: b)
                        : null,
                    onUnpay: _canWrite ? () => _unpayBill(b) : null,
                  ),
                  const SizedBox(height: 10),
                ],
              ],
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
                  onPressed: () => _openEditor(bundle),
                  icon: const Icon(Icons.add, size: 20),
                  label: const Text(
                    'Tambah tagihan rutin',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontFamily: 'NotoSans',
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
}

class _BillRowCard extends StatelessWidget {
  const _BillRowCard({
    required this.bill,
    required this.busy,
    required this.canWrite,
    this.onTap,
    this.onPay,
    this.onUnpay,
  });

  final RecurringBillItem bill;
  final bool busy;
  final bool canWrite;
  final VoidCallback? onTap;
  final VoidCallback? onPay;
  final VoidCallback? onUnpay;

  String _dueLabel() {
    if (bill.isPaid) return 'Lunas bulan ini';
    if (bill.isOverdue) return 'Lewat ${bill.daysUntilDue.abs()} hari';
    if (bill.daysUntilDue == 0) return 'Jatuh tempo hari ini';
    return 'Tgl ${bill.dueDay} (${bill.daysUntilDue} hari lagi)';
  }

  @override
  Widget build(BuildContext context) {
    final meta = <String>[
      _dueLabel(),
      if (bill.debtName != null) 'Utang: ${bill.debtName}',
      if (bill.debtName == null && bill.categoryName != null)
        bill.categoryName!,
      if (bill.accountName != null) bill.accountName!,
    ].join(' · ');

    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: bill.isOverdue ? AppColors.clay : AppColors.hairline,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              if (MediaQuery.sizeOf(context).width >= 370) ...[
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: bill.isPaid
                        ? FinanceColors.sage
                        : bill.isOverdue
                        ? FinanceColors.warmClaySurface
                        : AppColors.paper,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: bill.isPaid
                      ? const Icon(
                          Icons.check,
                          color: AppColors.forest,
                          size: 22,
                        )
                      : Text(
                          '${bill.dueDay}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: bill.isOverdue
                                ? AppColors.deepClay
                                : AppColors.ink,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bill.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      meta,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: bill.isOverdue
                            ? AppColors.deepClay
                            : AppColors.mutedInk,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      bill.amount.format(),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                        color: AppColors.ink,
                        fontFeatures: tabularNumbers,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (busy)
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (!bill.isPaid && onPay != null)
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(76, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: onPay,
                  child: const Text(
                    'Bayar',
                    style: TextStyle(fontFamily: 'NotoSans'),
                  ),
                )
              else if (bill.isPaid && onUnpay != null)
                TextButton(
                  onPressed: onUnpay,
                  child: const Text(
                    'Batal',
                    style: TextStyle(fontFamily: 'NotoSans'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BillFormSheet extends StatefulWidget {
  const _BillFormSheet({
    required this.repository,
    required this.accounts,
    required this.categories,
    required this.debts,
    this.existing,
  });

  final AuthRepository repository;
  final List<LedgerAccount> accounts;
  final List<SpendingCategory> categories;
  final List<DebtItem> debts;
  final RecurringBillItem? existing;

  @override
  State<_BillFormSheet> createState() => _BillFormSheetState();
}

class _BillFormSheetState extends State<_BillFormSheet> {
  late final TextEditingController _name;
  late final TextEditingController _amount;
  late final TextEditingController _dueDay;
  late final TextEditingController _note;
  String? _accountId;
  String? _categoryId;
  String? _debtId;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _amount = TextEditingController(
      text: e == null ? '' : formatThousands(e.amount.atomic.toString()),
    );
    _dueDay = TextEditingController(text: '${e?.dueDay ?? 1}');
    _note = TextEditingController(text: e?.note ?? '');
    _accountId = e?.accountId;
    _categoryId = e?.categoryId;
    _debtId = e?.debtId;
  }

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _dueDay.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final amt = parseMoneyInput(_amount.text, 0);
    final dueDay = int.tryParse(_dueDay.text.trim());
    if (name.isEmpty) {
      setState(() => _error = 'Isi nama tagihan.');
      return;
    }
    if (amt == null || amt <= 0) {
      setState(() => _error = 'Isi nominal tagihan.');
      return;
    }
    if (dueDay == null || dueDay < 1 || dueDay > 31) {
      setState(() => _error = 'Tanggal jatuh tempo harus 1 sampai 31.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final noteText = _note.text.trim().isEmpty ? null : _note.text.trim();
      if (widget.existing == null) {
        await widget.repository.createBill(
          name: name,
          amountAtomic: amt,
          dueDay: dueDay,
          accountId: _accountId,
          categoryId: _debtId == null ? _categoryId : null,
          debtId: _debtId,
          note: noteText,
        );
      } else {
        await widget.repository.updateBill(
          billId: widget.existing!.id,
          name: name,
          amountAtomic: amt,
          dueDay: dueDay,
          accountId: _accountId,
          clearAccount:
              _accountId == null && widget.existing!.accountId != null,
          categoryId: _debtId == null ? _categoryId : null,
          clearCategory:
              (_debtId != null || _categoryId == null) &&
              widget.existing!.categoryId != null,
          debtId: _debtId,
          clearDebt: _debtId == null && widget.existing!.debtId != null,
          note: noteText,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    } on NetworkException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
    if (existing == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('Hapus tagihan "${existing.name}"?'),
        content: const Text(
          'Riwayat transaksi yang sudah tercatat tetap aman di Riwayat.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await widget.repository.deleteBill(existing.id);
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    } on NetworkException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedAccount = widget.accounts
        .where((a) => a.id == _accountId)
        .firstOrNull;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.existing == null
                        ? 'Tambah tagihan rutin'
                        : 'Ubah tagihan rutin',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                if (widget.existing != null)
                  IconButton(
                    tooltip: 'Hapus tagihan',
                    onPressed: _saving ? null : _delete,
                    icon: const Icon(
                      Icons.delete_outline,
                      color: AppColors.deepClay,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Nama tagihan',
                hintText: 'Mis. Listrik PLN, Internet, Cicilan Rumah',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextFormField(
                    controller: _amount,
                    keyboardType: TextInputType.number,
                    inputFormatters: const [ThousandsFormatter()],
                    decoration: const InputDecoration(
                      labelText: 'Nominal bulanan',
                      prefixText: 'Rp ',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextFormField(
                    controller: _dueDay,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Tgl jatuh tempo',
                      hintText: '1-31',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Material(
              color: AppColors.paper,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.hairline),
              ),
              child: ListTile(
                leading: const Icon(
                  Icons.account_balance_wallet_outlined,
                  color: AppColors.forest,
                ),
                title: Text(
                  selectedAccount?.name ?? 'Pilih akun default (opsional)',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final picked = await showAccountPickerSheet(
                    context,
                    accounts: widget.accounts,
                    selectedId: _accountId,
                    title: 'Akun pembayaran',
                  );
                  if (picked != null && mounted) {
                    setState(() => _accountId = picked.id);
                  }
                },
              ),
            ),
            if (widget.debts.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Hubungkan ke cicilan utang (opsional)',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Tagihan biasa'),
                    selected: _debtId == null,
                    onSelected: (_) => setState(() => _debtId = null),
                  ),
                  for (final d in widget.debts)
                    ChoiceChip(
                      label: Text(d.name),
                      selected: _debtId == d.id,
                      onSelected: (_) => setState(() => _debtId = d.id),
                    ),
                ],
              ),
            ],
            if (_debtId == null && widget.categories.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Kategori pengeluaran',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in widget.categories)
                    ChoiceChip(
                      label: Text(c.name),
                      selected: _categoryId == c.id,
                      onSelected: (_) => setState(() => _categoryId = c.id),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(
                labelText: 'Catatan / nomor pelanggan (opsional)',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              AuthErrorNote(message: _error!),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      widget.existing == null
                          ? 'Simpan tagihan'
                          : 'Simpan perubahan',
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class UpcomingBillsCard extends StatelessWidget {
  const UpcomingBillsCard({
    super.key,
    required this.bills,
    required this.hideBalances,
    required this.onOpenBills,
  });

  final RecurringBillList bills;
  final bool hideBalances;
  final VoidCallback onOpenBills;

  @override
  Widget build(BuildContext context) {
    final unpaid = bills.items.where((b) => !b.isPaid).toList();
    if (unpaid.isEmpty) return const SizedBox.shrink();
    final next = unpaid.first;
    final statusText = next.isOverdue
        ? '${next.name} lewat ${next.daysUntilDue.abs()} hari'
        : next.daysUntilDue == 0
        ? '${next.name} jatuh tempo hari ini'
        : '${next.name} · tgl ${next.dueDay}';

    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: next.isOverdue ? AppColors.clay : AppColors.hairline,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onOpenBills,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: next.isOverdue
                      ? FinanceColors.warmClaySurface
                      : FinanceColors.apricot,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.event_repeat_outlined,
                  color: AppColors.deepClay,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${unpaid.length} tagihan rutin belum dibayar',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$statusText · Sisa ${hideBalances ? '••••••' : bills.remaining.format()}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.mutedInk,
                        fontFeatures: tabularNumbers,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.mutedInk),
            ],
          ),
        ),
      ),
    );
  }
}

class _BillsBundle {
  const _BillsBundle({
    required this.bills,
    required this.accounts,
    required this.categories,
    required this.debts,
  });

  final RecurringBillList bills;
  final List<LedgerAccount> accounts;
  final List<SpendingCategory> categories;
  final DebtList debts;
}
