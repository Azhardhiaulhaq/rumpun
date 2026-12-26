import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart';
import '../receipts/receipt_entry.dart';
import 'finance_tokens.dart';

/// Opens the unified, single-sheet transaction recorder.
/// Replaces the older two-step chooser + separate transfer dialog flow.
Future<bool> showQuickRecordSheet(
  BuildContext context,
  AuthRepository auth, {
  String initialMode = 'expense',
  String? initialAccountId,
  bool preferDebtTarget = false,
  int? initialAmountAtomic,
  String? initialDescription,
  DateTime? initialDate,
}) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => QuickRecordSheet(
      auth: auth,
      initialMode: initialMode,
      initialAccountId: initialAccountId,
      preferDebtTarget: preferDebtTarget,
      initialAmountAtomic: initialAmountAtomic,
      initialDescription: initialDescription,
      initialDate: initialDate,
    ),
  );
  return saved == true;
}

class QuickRecordSheet extends StatefulWidget {
  const QuickRecordSheet({
    super.key,
    required this.auth,
    this.initialMode = 'expense',
    this.initialAccountId,
    this.preferDebtTarget = false,
    this.initialAmountAtomic,
    this.initialDescription,
    this.initialDate,
  });

  final AuthRepository auth;
  final String initialMode;
  final String? initialAccountId;

  /// Opens Pindah aimed at the first active debt, for "Bayar utang" entry points.
  final bool preferDebtTarget;

  /// Prefills from a saved grocery receipt; the person still picks and saves.
  final int? initialAmountAtomic;
  final String? initialDescription;
  final DateTime? initialDate;

  @override
  State<QuickRecordSheet> createState() => _QuickRecordSheetState();
}

class _QuickRecordSheetState extends State<QuickRecordSheet> {
  final _form = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _destAmount = TextEditingController();
  final _description = TextEditingController();
  final _idempotencyKey = 'tx-${DateTime.now().microsecondsSinceEpoch}';

  late Future<
    (List<LedgerAccount>, List<SpendingCategory>, Dashboard, List<DebtItem>)
  >
  _data;

  // Primary modes: expense | income | transfer
  // Advanced modes (via menu): refund | opening_balance | adjustment
  late String _mode = widget.initialMode;
  String? _accountId;
  String? _destinationAccountId;
  // Set when Pindah targets a debt instead of an account.
  String? _debtId;
  late bool _wantsDebtTarget = widget.preferDebtTarget;
  String? _categoryId;
  DateTime _occurredAt = DateTime.now();
  bool _saving = false;
  bool _scanning = false;
  String? _scanNote;
  String? _error;

  @override
  void initState() {
    super.initState();
    _accountId = widget.initialAccountId;
    if (widget.initialAmountAtomic case final amount?) {
      _amount.text = formatThousands('$amount');
    }
    _description.text = widget.initialDescription ?? '';
    _occurredAt = widget.initialDate ?? _occurredAt;
    _data = _load();
    _amount.addListener(_onAmountChanged);
  }

  Future<
    (List<LedgerAccount>, List<SpendingCategory>, Dashboard, List<DebtItem>)
  >
  _load() async {
    final res = await Future.wait<Object>([
      widget.auth.accounts(),
      widget.auth.categories(),
      widget.auth.dashboard(),
      // Debts only enrich Pindah; recording still works if they fail to load.
      widget.auth
          .debts(direction: 'payable', status: 'active')
          .then<Object>(
            (list) => list.activeItems.where((d) => d.isPayable).toList(),
          )
          .catchError((Object _) => const <DebtItem>[]),
    ]);
    return (
      res[0] as List<LedgerAccount>,
      res[1] as List<SpendingCategory>,
      res[2] as Dashboard,
      res[3] as List<DebtItem>,
    );
  }

  void _onAmountChanged() {
    if (mounted && (_mode == 'adjustment' || _debtId != null)) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _amount.removeListener(_onAmountChanged);
    _amount.dispose();
    _destAmount.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _scanReceipt(
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories,
  ) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Scan struk atau bukti transfer',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Foto tidak disimpan di server. Hanya nominal, tanggal, dan keterangan yang dibaca.',
                style: TextStyle(fontSize: 12.5, color: AppColors.mutedInk),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.photo_camera_outlined,
                  color: AppColors.forest,
                ),
                title: const Text(
                  'Ambil foto struk',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.photo_library_outlined,
                  color: AppColors.forest,
                ),
                title: const Text(
                  'Pilih dari galeri / screenshot',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.receipt_long_outlined,
                  color: AppColors.forest,
                ),
                title: const Text(
                  'Struk belanja, sekalian isi Dapur dan Stok',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _scanGroceries();
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;
    final picker = ImagePicker();
    XFile? picked;
    try {
      picked = await picker.pickImage(
        source: source,
        maxWidth: 1600,
        imageQuality: 82,
      );
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Tidak bisa membuka kamera atau galeri.');
      }
      return;
    }
    if (picked == null || !mounted) return;
    setState(() {
      _scanning = true;
      _error = null;
      _scanNote = null;
    });
    try {
      final bytes = await picked.readAsBytes();
      final lower = picked.name.toLowerCase();
      final mime = lower.endsWith('.png')
          ? 'image/png'
          : lower.endsWith('.webp')
          ? 'image/webp'
          : 'image/jpeg';
      final parsed = await widget.auth.parseReceipt(
        imageBase64: base64Encode(bytes),
        mimeType: mime,
      );
      if (!mounted) return;
      setState(() {
        _scanning = false;
        if (const {
          'expense',
          'income',
          'transfer',
        }.contains(parsed.transactionType)) {
          _mode = parsed.transactionType;
        }
        if (parsed.suggestedAccountId != null &&
            accounts.any((a) => a.id == parsed.suggestedAccountId)) {
          _accountId = parsed.suggestedAccountId;
        }
        if (parsed.suggestedCategoryId != null &&
            categories.any((c) => c.id == parsed.suggestedCategoryId)) {
          _categoryId = parsed.suggestedCategoryId;
        }
        if (parsed.amountAtomic != null && parsed.amountAtomic! > 0) {
          _amount.text = formatThousands(parsed.amountAtomic.toString());
        }
        if (parsed.description != null &&
            parsed.description!.trim().isNotEmpty) {
          _description.text = parsed.description!.trim();
        }
        if (parsed.occurredAt != null) {
          _occurredAt = parsed.occurredAt!;
        }
        _scanNote = parsed.notes != null && parsed.notes!.trim().isNotEmpty
            ? 'Terbaca dari struk: ${parsed.notes}'
            : 'Data terisi dari struk. Periksa sebentar sebelum simpan.';
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _scanning = false;
          _error = e.message;
        });
      }
    } on NetworkException catch (e) {
      if (mounted) {
        setState(() {
          _scanning = false;
          _error = e.message;
        });
      }
    }
  }

  Future<void> _scanGroceries() async {
    final result = await openGroceryScan(context, widget.auth);
    if (result.expenseRecorded && mounted) Navigator.pop(context, true);
  }

  void _addShortcut(int delta, int minorUnit) {
    if (minorUnit != 0) return;
    final current = parseMoneyInput(_amount.text, 0) ?? 0;
    final next = current + delta;
    final formatted = ThousandsFormatter()
        .formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(text: next.toString()),
        )
        .text;
    _amount.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
    setState(() => _error = null);
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _occurredAt,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked == null || !mounted) return;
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

  Future<void> _quickCreateCategory(String type) async {
    final nameCtrl = TextEditingController();
    String? dialogError;
    final created = await showDialog<SpendingCategory>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: Text(
            type == 'income'
                ? 'Kategori pemasukan baru'
                : 'Kategori pengeluaran baru',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Nama kategori',
                  hintText: 'Contoh: Kopi, Rumah, Bonus',
                ),
              ),
              if (dialogError != null) ...[
                const SizedBox(height: 10),
                Text(
                  dialogError!,
                  style: const TextStyle(
                    color: AppColors.deepClay,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () async {
                final text = nameCtrl.text.trim();
                if (text.isEmpty) {
                  setDialogState(
                    () => dialogError = 'Tulis nama kategori dulu.',
                  );
                  return;
                }
                try {
                  final cat = await widget.auth.createCategory(
                    name: text,
                    type: type,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext, cat);
                } catch (e) {
                  setDialogState(() => dialogError = describeAuthError(e));
                }
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
    if (created != null && mounted) {
      final next = _load();
      setState(() {
        _categoryId = created.id;
        _data = next;
      });
    }
  }

  Future<void> _submit(
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories,
    List<DebtItem> debts,
  ) async {
    if (_saving) return;
    if (!(_form.currentState?.validate() ?? false)) return;

    final source = accounts.where((a) => a.id == _accountId).firstOrNull;
    if (source == null) {
      setState(() => _error = 'Pilih akun terlebih dahulu.');
      return;
    }

    final parsedAmount = parseMoneyInput(_amount.text, source.minorUnit);
    if (parsedAmount == null || (_mode != 'adjustment' && parsedAmount <= 0)) {
      setState(() => _error = 'Isi jumlah transaksi yang sah.');
      return;
    }

    final debt = _mode == 'transfer'
        ? debts.where((d) => d.id == _debtId).firstOrNull
        : null;
    if (debt != null) {
      if (parsedAmount > debt.remaining.atomic) {
        setState(
          () => _error =
              'Melebihi sisa utang ${debt.remaining.format()}. Kurangi jumlahnya.',
        );
        return;
      }
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        final note = _description.text.trim();
        await widget.auth.recordDebtPayment(
          debtId: debt.id,
          amountAtomic: parsedAmount,
          accountId: source.id,
          occurredAt: _occurredAt,
          note: note.isEmpty ? null : note,
          idempotencyKey: _idempotencyKey,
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

    if (_mode == 'transfer') {
      final dest = accounts
          .where((a) => a.id == _destinationAccountId)
          .firstOrNull;
      if (dest == null || dest.id == source.id) {
        setState(() => _error = 'Pilih akun tujuan yang berbeda.');
        return;
      }
      int? destAtomic;
      if (dest.currency != source.currency) {
        destAtomic = parseMoneyInput(_destAmount.text, dest.minorUnit);
        if (destAtomic == null || destAtomic <= 0) {
          setState(
            () => _error = 'Isi jumlah yang diterima dalam ${dest.currency}.',
          );
          return;
        }
      }
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        await widget.auth.createTransfer(
          fromAccountId: source.id,
          toAccountId: dest.id,
          amountAtomic: parsedAmount,
          destinationAmountAtomic: destAtomic,
          description: _description.text.trim().isEmpty
              ? 'Pindah dana'
              : _description.text.trim(),
          occurredAt: _occurredAt,
          idempotencyKey: _idempotencyKey,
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

    if (_mode == 'adjustment') {
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        await widget.auth.correctBalance(
          accountId: source.id,
          balanceAtomic: parsedAmount,
          description: _description.text.trim().isEmpty
              ? null
              : _description.text.trim(),
          idempotencyKey: _idempotencyKey,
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

    final needsCategory =
        _mode == 'expense' || _mode == 'income' || _mode == 'refund';
    final catType = _mode == 'income' ? 'income' : 'expense';
    final validCats = categories.where((c) => c.type == catType).toList();
    String? chosenCatId = _categoryId;
    if (needsCategory &&
        (chosenCatId == null || !validCats.any((c) => c.id == chosenCatId))) {
      chosenCatId = validCats.firstOrNull?.id;
    }
    if (needsCategory && chosenCatId == null) {
      setState(() => _error = 'Tambahkan atau pilih kategori terlebih dahulu.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.createTransaction(
        accountId: source.id,
        categoryId: needsCategory ? chosenCatId : null,
        transactionType: _mode,
        amountAtomic: parsedAmount,
        description: _description.text.trim().isEmpty
            ? (validCats.where((c) => c.id == chosenCatId).firstOrNull?.name ??
                  transactionTypeLabel(_mode))
            : _description.text.trim(),
        occurredAt: _occurredAt,
        idempotencyKey: _idempotencyKey,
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

  String get _submitLabel => switch (_mode) {
    'expense' => 'Catat pengeluaran',
    'income' => 'Catat pemasukan',
    'transfer' => 'Catat pindah dana',
    'refund' => 'Catat pengembalian',
    'opening_balance' => 'Simpan saldo awal',
    'adjustment' => 'Simpan koreksi saldo',
    _ => 'Simpan catatan',
  };

  bool get _isPrimaryMode =>
      _mode == 'expense' || _mode == 'income' || _mode == 'transfer';

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final selectedDay = DateTime(
      _occurredAt.year,
      _occurredAt.month,
      _occurredAt.day,
    );
    final isToday = selectedDay == today;
    final isYesterday = today.difference(selectedDay).inDays == 1;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 14, 20, 22 + bottom),
      child: SingleChildScrollView(
        child: FutureBuilder<(List<LedgerAccount>, List<SpendingCategory>, Dashboard, List<DebtItem>)>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: AppColors.forest),
                    SizedBox(height: 12),
                    Text('Menyiapkan akun dan kategori...'),
                  ],
                ),
              );
            }
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AuthErrorNote(message: describeAuthError(snapshot.error!)),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        final next = _load();
                        setState(() {
                          _data = next;
                        });
                      },
                      child: const Text('Coba lagi'),
                    ),
                  ],
                ),
              );
            }
            final (allAccounts, allCategories, dashboard, allDebts) =
                snapshot.data!;
            final balances = {
              for (final a in dashboard.holdings) a.accountId: a.balance,
            };
            final usableAccounts = _mode == 'adjustment'
                ? allAccounts
                      .where(
                        (a) => !const {
                          'investment',
                          'physical_asset',
                          'other',
                        }.contains(a.kind),
                      )
                      .toList()
                : allAccounts;

            if (usableAccounts.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Belum ada akun',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Tambahkan minimal satu akun di tab Akun & aset sebelum mencatat transaksi.',
                      style: TextStyle(color: AppColors.mutedInk),
                    ),
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Tutup'),
                    ),
                  ],
                ),
              );
            }

            // Pinned daily accounts come first, then bank/cash kinds.
            final sortedAccounts = [...usableAccounts]
              ..sort((a, b) {
                if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
                final byKind = accountKindOrder(
                  a.kind,
                ).compareTo(accountKindOrder(b.kind));
                if (byKind != 0) return byKind;
                return a.name.toLowerCase().compareTo(b.name.toLowerCase());
              });
            if (_accountId == null ||
                !sortedAccounts.any((a) => a.id == _accountId)) {
              _accountId = sortedAccounts.first.id;
            }
            final source = sortedAccounts.firstWhere((a) => a.id == _accountId);
            if (_mode == 'transfer' &&
                (_destinationAccountId == null ||
                    _destinationAccountId == source.id ||
                    !sortedAccounts.any(
                      (a) => a.id == _destinationAccountId,
                    )) &&
                sortedAccounts.length >= 2) {
              _destinationAccountId = sortedAccounts
                  .firstWhere((a) => a.id != source.id)
                  .id;
            }
            final destination = _destinationAccountId == null
                ? null
                : sortedAccounts
                      .where(
                        (a) =>
                            a.id == _destinationAccountId && a.id != source.id,
                      )
                      .firstOrNull;
            final payableDebts = allDebts
                .where((d) => d.principal.currency == source.currency)
                .toList();
            if (_debtId != null && !payableDebts.any((d) => d.id == _debtId)) {
              _debtId = null;
            }
            // With a single account, a debt is the only place Pindah can go.
            if (_mode == 'transfer' &&
                (_wantsDebtTarget || sortedAccounts.length < 2)) {
              _debtId ??= payableDebts.firstOrNull?.id;
              _wantsDebtTarget = false;
            }
            final targetDebt = _mode == 'transfer'
                ? payableDebts.where((d) => d.id == _debtId).firstOrNull
                : null;
            final crossCurrency =
                targetDebt == null &&
                destination != null &&
                destination.currency != source.currency;

            final catType = _mode == 'income' ? 'income' : 'expense';
            final categories = allCategories
                .where((c) => c.type == catType)
                .toList();
            if (_categoryId != null &&
                !categories.any((c) => c.id == _categoryId)) {
              _categoryId = null;
            }
            _categoryId ??= categories.firstOrNull?.id;

            final currentBalance = balances[source.id];
            final targetVal = _mode == 'adjustment'
                ? parseMoneyInput(_amount.text, source.minorUnit)
                : null;
            final adjustmentDelta = currentBalance == null || targetVal == null
                ? null
                : targetVal - currentBalance.atomic;

            // Show up to 5 quick accounts (always keeping selected visible).
            final quickAccounts = <LedgerAccount>[
              source,
              ...sortedAccounts.where((a) => a.id != source.id).take(4),
            ];

            return Form(
              key: _form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _isPrimaryMode
                              ? 'Catat'
                              : transactionTypeLabel(_mode),
                          style: Theme.of(
                            context,
                          ).textTheme.headlineMedium?.copyWith(fontSize: 20),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _scanning || _saving
                            ? null
                            : () => _scanReceipt(sortedAccounts, allCategories),
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.forest,
                          backgroundColor: FinanceColors.sage,
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: _scanning
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.document_scanner_outlined,
                                size: 17,
                              ),
                        label: Text(
                          _scanning ? 'Membaca…' : 'Pindai',
                          style: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      PopupMenuButton<String>(
                        tooltip: 'Jenis catatan lain',
                        icon: const Icon(Icons.more_horiz),
                        onSelected: (value) => setState(() {
                          _error = null;
                          if (value == 'debt_payment') {
                            _mode = 'transfer';
                            _debtId = payableDebts.firstOrNull?.id;
                          } else {
                            _mode = value;
                          }
                        }),
                        itemBuilder: (_) => [
                          if (payableDebts.isNotEmpty)
                            const PopupMenuItem(
                              value: 'debt_payment',
                              child: Text('Bayar utang'),
                            ),
                          const PopupMenuItem(
                            value: 'refund',
                            child: Text('Pengembalian dana'),
                          ),
                          const PopupMenuItem(
                            value: 'opening_balance',
                            child: Text('Saldo awal'),
                          ),
                          const PopupMenuItem(
                            value: 'adjustment',
                            child: Text('Koreksi saldo'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_scanNote != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: FinanceColors.sage,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.receipt_long_outlined,
                            size: 16,
                            color: AppColors.forest,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _scanNote!,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppColors.forest,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: AppColors.paper,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Row(
                      children: [
                        for (final (value, label) in const [
                          ('expense', 'Keluar'),
                          ('income', 'Masuk'),
                          ('transfer', 'Pindah'),
                        ])
                          Expanded(
                            child: _ModeSegment(
                              label: label,
                              selected: _mode == value,
                              accentClay: value == 'expense',
                              onTap: () => setState(() {
                                _mode = value;
                                _error = null;
                              }),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    decoration: BoxDecoration(
                      color: AppColors.paper,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _mode == 'adjustment'
                              ? 'Saldo sebenarnya di ${source.name}'
                              : 'Jumlah (${source.currency})',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.mutedInk,
                          ),
                        ),
                        TextFormField(
                          controller: _amount,
                          autofocus: true,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          inputFormatters: source.minorUnit == 0
                              ? const [ThousandsFormatter()]
                              : null,
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            color: FinanceColors.slate,
                            fontFeatures: tabularNumbers,
                          ),
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 4,
                            ),
                            prefixText:
                                '${source.currency == 'IDR' ? 'Rp' : source.currency} ',
                            prefixStyle: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              color: AppColors.mutedInk,
                            ),
                            hintText: '0',
                            hintStyle: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w700,
                              color: AppColors.quietInk,
                            ),
                          ),
                          validator: (value) {
                            final parsed = parseMoneyInput(
                              value ?? '',
                              source.minorUnit,
                            );
                            if (parsed == null ||
                                (_mode != 'adjustment' && parsed <= 0)) {
                              return 'Isi jumlahnya.';
                            }
                            return null;
                          },
                        ),
                        if (source.minorUnit == 0 && _mode != 'adjustment') ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final (label, delta) in const [
                                ('+10rb', 10000),
                                ('+25rb', 25000),
                                ('+50rb', 50000),
                                ('+100rb', 100000),
                                ('+500rb', 500000),
                              ])
                                ActionChip(
                                  label: Text(label),
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.padded,
                                  backgroundColor: AppColors.surface,
                                  side: const BorderSide(
                                    color: AppColors.hairline,
                                  ),
                                  labelStyle: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.ink,
                                  ),
                                  onPressed: () =>
                                      _addShortcut(delta, source.minorUnit),
                                ),
                            ],
                          ),
                        ],
                        if (_mode == 'adjustment' &&
                            currentBalance != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            adjustmentDelta == null
                                ? 'Saldo tercatat: ${currentBalance.format()}'
                                : adjustmentDelta == 0
                                ? 'Saldo tercatat sama: ${currentBalance.format()}'
                                : 'Tercatat ${currentBalance.format()} · Koreksi ${adjustmentDelta > 0 ? '+' : '−'}${Money(atomic: adjustmentDelta.abs(), currency: source.currency, minorUnit: source.minorUnit).format()}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.mutedInk,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_mode == 'transfer') ...[
                    if (sortedAccounts.length < 2 && payableDebts.isEmpty)
                      const AuthErrorNote(
                        message:
                            'Pindah dana butuh dua akun. Tambahkan akun lain di tab Akun & aset.',
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: _TransferAccountCard(
                              label: 'Dari akun',
                              title: source.name,
                              detail: balances[source.id]?.compact,
                              onTap: () async {
                                final picked = await showAccountPickerSheet(
                                  context,
                                  accounts: sortedAccounts,
                                  selectedId: source.id,
                                  balances: balances,
                                  title: 'Pilih akun asal',
                                );
                                if (picked != null && mounted) {
                                  setState(() {
                                    _accountId = picked.id;
                                    if (_destinationAccountId == picked.id) {
                                      _destinationAccountId = null;
                                    }
                                  });
                                }
                              },
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 8),
                            child: Icon(
                              Icons.arrow_forward,
                              size: 20,
                              color: AppColors.mutedInk,
                            ),
                          ),
                          Expanded(
                            child: _TransferAccountCard(
                              label: targetDebt == null
                                  ? 'Ke akun'
                                  : 'Bayar utang',
                              title: targetDebt?.name ?? destination?.name,
                              detail: targetDebt != null
                                  ? 'Sisa ${targetDebt.remaining.compact}'
                                  : destination == null
                                  ? null
                                  : balances[destination.id]?.compact,
                              onTap: () async {
                                final picked = await showTransferTargetSheet(
                                  context,
                                  accounts: sortedAccounts
                                      .where((a) => a.id != source.id)
                                      .toList(),
                                  debts: payableDebts,
                                  selectedAccountId: targetDebt == null
                                      ? destination?.id
                                      : null,
                                  selectedDebtId: targetDebt?.id,
                                  balances: balances,
                                );
                                if (picked != null && mounted) {
                                  setState(() {
                                    _error = null;
                                    if (picked.debt != null) {
                                      _debtId = picked.debt!.id;
                                    } else {
                                      _debtId = null;
                                      _destinationAccountId =
                                          picked.account!.id;
                                    }
                                  });
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    if (targetDebt != null) ...[
                      const SizedBox(height: 10),
                      _DebtPayoffPreview(
                        source: source,
                        debt: targetDebt,
                        amountAtomic: parseMoneyInput(
                          _amount.text,
                          source.minorUnit,
                        ),
                      ),
                    ],
                    if (crossCurrency) ...[
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _destAmount,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: destination.minorUnit == 0
                            ? const [ThousandsFormatter()]
                            : null,
                        decoration: InputDecoration(
                          labelText:
                              'Jumlah diterima (${destination.currency})',
                          prefixText: '${destination.currency} ',
                        ),
                      ),
                    ],
                  ] else ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _mode == 'income' || _mode == 'refund'
                              ? 'Masuk ke akun'
                              : 'Dari akun',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                        if (sortedAccounts.length > quickAccounts.length)
                          TextButton(
                            onPressed: () async {
                              final picked = await showAccountPickerSheet(
                                context,
                                accounts: sortedAccounts,
                                selectedId: source.id,
                                balances: balances,
                              );
                              if (picked != null && mounted) {
                                setState(() {
                                  if (picked.currency != source.currency) {
                                    _amount.clear();
                                  }
                                  _accountId = picked.id;
                                });
                              }
                            },
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            child: Text('Semua (${sortedAccounts.length})'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final account in quickAccounts) ...[
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: _QuickChoiceChip(
                                icon: accountKindIcon(account.kind),
                                label: account.name,
                                selected: account.id == source.id,
                                onTap: () => setState(() {
                                  if (account.currency != source.currency) {
                                    _amount.clear();
                                  }
                                  _accountId = account.id;
                                }),
                              ),
                            ),
                          ],
                          if (sortedAccounts.length > quickAccounts.length)
                            _QuickChoiceChip(
                              icon: Icons.more_horiz,
                              label: 'Lainnya',
                              selected: false,
                              onTap: () async {
                                final picked = await showAccountPickerSheet(
                                  context,
                                  accounts: sortedAccounts,
                                  selectedId: source.id,
                                  balances: balances,
                                );
                                if (picked != null && mounted) {
                                  setState(() {
                                    if (picked.currency != source.currency) {
                                      _amount.clear();
                                    }
                                    _accountId = picked.id;
                                  });
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_mode == 'expense' ||
                      _mode == 'income' ||
                      _mode == 'refund') ...[
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Kategori',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => _quickCreateCategory(catType),
                          icon: const Icon(Icons.add, size: 17),
                          label: const Text(
                            'Baru',
                            style: TextStyle(fontFamily: 'NotoSans'),
                          ),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    if (categories.isEmpty)
                      const Text(
                        'Belum ada kategori. Tekan Baru untuk membuat kategori pertama.',
                        style: TextStyle(
                          color: AppColors.mutedInk,
                          fontSize: 13,
                        ),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final c in categories)
                            _QuickChoiceChip(
                              label: c.name,
                              selected: c.id == _categoryId,
                              onTap: () => setState(() => _categoryId = c.id),
                            ),
                        ],
                      ),
                  ],
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _description,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: _mode == 'adjustment'
                          ? 'Alasan koreksi (opsional)'
                          : 'Keterangan',
                      hintText: targetDebt != null
                          ? 'Contoh: Cicilan Desember'
                          : _mode == 'transfer'
                          ? 'Contoh: Isi kantong belanja'
                          : 'Contoh: Makan siang, Listrik, Gaji',
                    ),
                  ),
                  if (_mode != 'adjustment') ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _QuickChoiceChip(
                          label: 'Hari ini',
                          selected: isToday,
                          onTap: () =>
                              setState(() => _occurredAt = DateTime.now()),
                        ),
                        _QuickChoiceChip(
                          label: 'Kemarin',
                          selected: isYesterday,
                          onTap: () => setState(
                            () => _occurredAt = DateTime.now().subtract(
                              const Duration(days: 1),
                            ),
                          ),
                        ),
                        _QuickChoiceChip(
                          icon: Icons.calendar_today_outlined,
                          label: isToday || isYesterday
                              ? 'Tanggal lain'
                              : formatShortDate(_occurredAt),
                          selected: !isToday && !isYesterday,
                          onTap: _pickDate,
                        ),
                      ],
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    AuthErrorNote(message: _error!),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                      backgroundColor: _mode == 'expense'
                          ? AppColors.clay
                          : AppColors.forest,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: _saving
                        ? null
                        : () => _submit(
                            sortedAccounts,
                            allCategories,
                            payableDebts,
                          ),
                    child: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            targetDebt != null ? 'Bayar utang' : _submitLabel,
                            style: const TextStyle(
                              fontFamily: 'NotoSans',
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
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

class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    required this.label,
    required this.selected,
    required this.onTap,
    this.accentClay = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool accentClay;

  @override
  Widget build(BuildContext context) {
    final bg = !selected
        ? Colors.transparent
        : accentClay
        ? FinanceColors.apricot
        : FinanceColors.sage;
    final fg = !selected
        ? AppColors.mutedInk
        : accentClay
        ? AppColors.deepClay
        : AppColors.forest;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              color: fg,
              fontSize: 13.5,
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickChoiceChip extends StatelessWidget {
  const _QuickChoiceChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? FinanceColors.sage : AppColors.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? AppColors.forest : AppColors.hairline,
          width: selected ? 1.4 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 16,
                    color: selected ? AppColors.forest : AppColors.mutedInk,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? AppColors.forest : AppColors.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TransferAccountCard extends StatelessWidget {
  const _TransferAccountCard({
    required this.label,
    required this.title,
    required this.detail,
    required this.onTap,
  });

  final String label;
  final String? title;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.hairline),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.mutedInk,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                title ?? 'Pilih tujuan',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: title == null ? AppColors.deepClay : AppColors.ink,
                ),
              ),
              if (detail != null) ...[
                const SizedBox(height: 2),
                Text(
                  detail!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.mutedInk,
                    fontFeatures: tabularNumbers,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// States both effects of paying a debt from an account before saving.
class _DebtPayoffPreview extends StatelessWidget {
  const _DebtPayoffPreview({
    required this.source,
    required this.debt,
    required this.amountAtomic,
  });

  final LedgerAccount source;
  final DebtItem debt;
  final int? amountAtomic;

  @override
  Widget build(BuildContext context) {
    final amount = amountAtomic ?? 0;
    final over = amount > debt.remaining.atomic;
    final after = Money(
      atomic: (debt.remaining.atomic - amount).clamp(0, debt.remaining.atomic),
      currency: debt.remaining.currency,
      minorUnit: debt.remaining.minorUnit,
    );
    // Keep "Rp" on the same line as its number when the sentence wraps.
    String money(Money m) => m.format().replaceAll(' ', '\u00A0');
    final String text;
    if (amount <= 0) {
      text =
          'Saldo ${source.name} berkurang, sisa utang ke ${debt.counterparty} ikut berkurang.';
    } else if (over) {
      text = 'Melebihi sisa utang ${money(debt.remaining)}.';
    } else if (after.atomic == 0) {
      text = 'Utang ke ${debt.counterparty} lunas setelah ini.';
    } else {
      text = 'Sisa utang ke ${debt.counterparty} jadi ${money(after)}.';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: over ? FinanceColors.warmClaySurface : FinanceColors.sage,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            over ? Icons.error_outline : Icons.handshake_outlined,
            size: 18,
            color: over ? AppColors.deepClay : AppColors.forest,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: over ? AppColors.deepClay : AppColors.forest,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
