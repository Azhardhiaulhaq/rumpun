import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart';
import 'finance_tokens.dart';

/// Opens a unified detail & quick-edit sheet for an existing ledger entry.
/// Returns true if the transaction was edited, linked to a debt, or reversed.
Future<bool> showTransactionDetailSheet(
  BuildContext context, {
  required AuthRepository repository,
  required LedgerEntry entry,
  required List<LedgerAccount> accounts,
  required List<SpendingCategory> categories,
  required bool canWrite,
}) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => _TransactionDetailSheet(
      repository: repository,
      entry: entry,
      accounts: accounts,
      categories: categories,
      canWrite: canWrite,
    ),
  );
  return changed ?? false;
}

class _TransactionDetailSheet extends StatefulWidget {
  const _TransactionDetailSheet({
    required this.repository,
    required this.entry,
    required this.accounts,
    required this.categories,
    required this.canWrite,
  });

  final AuthRepository repository;
  final LedgerEntry entry;
  final List<LedgerAccount> accounts;
  final List<SpendingCategory> categories;
  final bool canWrite;

  @override
  State<_TransactionDetailSheet> createState() =>
      _TransactionDetailSheetState();
}

class _TransactionDetailSheetState extends State<_TransactionDetailSheet> {
  late final TextEditingController _description;
  late final TextEditingController _amount;
  late DateTime _occurredAt;
  String? _accountId;
  String? _categoryId;
  bool _saving = false;
  String? _error;

  bool get _isEditable => widget.canWrite && widget.entry.type != 'reversal';
  bool get _supportsCategory =>
      const {'expense', 'income', 'refund'}.contains(widget.entry.type);
  bool get _canSwitchAccount =>
      widget.entry.type != 'transfer' && widget.entry.accountId != null;
  bool get _canLinkDebt =>
      widget.canWrite &&
      const {'expense', 'income'}.contains(widget.entry.type);

  int get _minorUnit =>
      widget.entry.amount.minorUnit ??
      defaultMinorUnit(widget.entry.amount.currency);

  @override
  void initState() {
    super.initState();
    _description = TextEditingController(text: widget.entry.description);
    _amount = TextEditingController(
      text: _minorUnit == 0
          ? formatThousands(widget.entry.amount.atomic.toString())
          : (widget.entry.amount.atomic / _pow10(_minorUnit)).toStringAsFixed(
              _minorUnit,
            ),
    );
    _occurredAt = widget.entry.occurredAt;
    _accountId = widget.entry.accountId;
    _categoryId = widget.entry.categoryId;
  }

  @override
  void dispose() {
    _description.dispose();
    _amount.dispose();
    super.dispose();
  }

  int _pow10(int n) {
    var r = 1;
    for (var i = 0; i < n; i++) {
      r *= 10;
    }
    return r;
  }

  int? _parseAmount() => parseMoneyInput(_amount.text, _minorUnit);

  Future<void> _save() async {
    final desc = _description.text.trim();
    final amt = _parseAmount();
    if (desc.isEmpty) {
      setState(() => _error = 'Keterangan tidak boleh kosong.');
      return;
    }
    if (amt == null || amt <= 0) {
      setState(() => _error = 'Masukkan nominal yang valid.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.updateTransaction(
        transactionId: widget.entry.id,
        description: desc != widget.entry.description ? desc : null,
        amountAtomic: amt != widget.entry.amount.atomic ? amt : null,
        occurredAt: _occurredAt != widget.entry.occurredAt ? _occurredAt : null,
        categoryId: _supportsCategory && _categoryId != widget.entry.categoryId
            ? _categoryId
            : null,
        clearCategory:
            _supportsCategory &&
            _categoryId == null &&
            widget.entry.categoryId != null,
        accountId: _canSwitchAccount && _accountId != widget.entry.accountId
            ? _accountId
            : null,
      );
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

  Future<void> _linkToDebt() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final list = await widget.repository.debts(status: 'active');
      if (!mounted) return;
      setState(() => _saving = false);
      final matching = list.items
          .where((d) => d.principal.currency == widget.entry.amount.currency)
          .toList();
      if (matching.isEmpty) {
        setState(
          () => _error =
              'Belum ada utang/piutang aktif dengan mata uang ${widget.entry.amount.currency}.',
        );
        return;
      }
      final picked = await showModalBottomSheet<DebtItem>(
        context: context,
        backgroundColor: AppColors.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Hubungkan ke utang atau piutang',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Saldo bank tidak akan dipotong dua kali.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.mutedInk),
                ),
                const SizedBox(height: 12),
                for (final d in matching)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      d.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${d.counterparty} · Sisa ${d.remaining.format()}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).pop(d),
                  ),
              ],
            ),
          ),
        ),
      );
      if (picked == null || !mounted) return;
      setState(() {
        _saving = true;
        _error = null;
      });
      await widget.repository.recordDebtPayment(
        debtId: picked.id,
        ledgerTransactionId: widget.entry.id,
        note: widget.entry.description,
        idempotencyKey:
            'link-debt-${picked.id}-${widget.entry.id}-${DateTime.now().millisecondsSinceEpoch}',
      );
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

  Future<void> _reverse() async {
    final reasonController = TextEditingController(text: 'Salah catat');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Batalkan transaksi ini?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Saldo akun akan dikembalikan dengan entri pembalik agar riwayat tetap rapi.',
              style: TextStyle(fontSize: 13.5, color: AppColors.mutedInk),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonController,
              decoration: const InputDecoration(labelText: 'Alasan pembatalan'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Batalkan transaksi'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final reason = reasonController.text.trim().isEmpty
        ? 'Dibatalkan pengguna'
        : reasonController.text.trim();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.reverseTransaction(
        transactionId: widget.entry.id,
        reason: reason,
        idempotencyKey:
            'reverse-${widget.entry.id}-${DateTime.now().millisecondsSinceEpoch}',
      );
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
    final activeAccounts = widget.accounts
        .where(
          (a) => !a.isArchived && a.currency == widget.entry.amount.currency,
        )
        .toList();
    final selectedAccount = activeAccounts
        .where((a) => a.id == _accountId)
        .firstOrNull;
    final catType = widget.entry.type == 'income' ? 'income' : 'expense';
    final matchingCategories = widget.categories
        .where((c) => c.type == catType)
        .toList();

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.hairline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        transactionTypeLabel(widget.entry.type),
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.forest,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _isEditable
                            ? 'Detail & ubah transaksi'
                            : 'Detail transaksi',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Tutup',
                  onPressed: () => Navigator.of(context).pop(false),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (widget.entry.type == 'transfer') ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.paper,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Text(
                  '${widget.entry.accountName ?? 'Akun asal'} -> ${widget.entry.destinationAccountName ?? 'Akun tujuan'}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextFormField(
              controller: _amount,
              enabled: _isEditable,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: widget.entry.amount.minorUnit == 0
                  ? const [ThousandsFormatter()]
                  : null,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                fontFeatures: tabularNumbers,
              ),
              decoration: InputDecoration(
                labelText: 'Nominal (${widget.entry.amount.currency})',
                prefixText: widget.entry.amount.currency == 'IDR'
                    ? 'Rp '
                    : '${widget.entry.amount.currency} ',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _description,
              enabled: _isEditable,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Keterangan'),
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
                  Icons.calendar_today_outlined,
                  size: 20,
                  color: AppColors.forest,
                ),
                title: Text(
                  formatShortDate(_occurredAt),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text('Tanggal transaksi'),
                trailing: _isEditable ? const Icon(Icons.chevron_right) : null,
                onTap: !_isEditable
                    ? null
                    : () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _occurredAt,
                          firstDate: DateTime(2015),
                          lastDate: DateTime.now().add(
                            const Duration(days: 365),
                          ),
                        );
                        if (picked != null && mounted) {
                          setState(() {
                            _occurredAt = DateTime(
                              picked.year,
                              picked.month,
                              picked.day,
                              _occurredAt.hour,
                              _occurredAt.minute,
                            );
                          });
                        }
                      },
              ),
            ),
            if (_canSwitchAccount && activeAccounts.isNotEmpty) ...[
              const SizedBox(height: 12),
              Material(
                color: AppColors.paper,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: AppColors.hairline),
                ),
                child: ListTile(
                  leading: Icon(
                    selectedAccount == null
                        ? Icons.account_balance_wallet_outlined
                        : accountKindIcon(selectedAccount.kind),
                    color: AppColors.forest,
                  ),
                  title: Text(
                    selectedAccount?.name ?? widget.entry.accountName ?? 'Akun',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Akun'),
                  trailing: _isEditable
                      ? const Icon(Icons.chevron_right)
                      : null,
                  onTap: !_isEditable
                      ? null
                      : () async {
                          final picked = await showAccountPickerSheet(
                            context,
                            accounts: activeAccounts,
                            selectedId: _accountId,
                            title: 'Ganti akun',
                          );
                          if (picked != null && mounted) {
                            setState(() => _accountId = picked.id);
                          }
                        },
                ),
              ),
            ],
            if (_supportsCategory && matchingCategories.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text(
                'Kategori',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in matchingCategories)
                    ChoiceChip(
                      label: Text(c.name),
                      selected: _categoryId == c.id,
                      onSelected: !_isEditable
                          ? null
                          : (_) => setState(() => _categoryId = c.id),
                    ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              AuthErrorNote(message: _error!),
            ],
            if (_isEditable) ...[
              const SizedBox(height: 18),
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
                    : const Text('Simpan perubahan'),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_canLinkDebt)
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _linkToDebt,
                      icon: const Icon(Icons.link, size: 18),
                      label: const Text('Hubungkan ke Utang'),
                    ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.deepClay,
                    ),
                    onPressed: _saving ? null : _reverse,
                    icon: const Icon(Icons.undo, size: 18),
                    label: const Text('Batalkan transaksi'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
