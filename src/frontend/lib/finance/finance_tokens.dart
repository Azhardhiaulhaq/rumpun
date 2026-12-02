import 'package:flutter/material.dart';

import '../api/models.dart';
import '../main.dart';

class FinanceColors {
  static const sage = Color(0xFFEDF2ED);
  static const apricot = Color(0xFFFFE9DB);
  static const slate = Color(0xFF354C60);
  static const softSlate = Color(0xFFF1F4F7);
  static const warmClaySurface = Color(0xFFFBE7DC);
}

const tabularNumbers = [FontFeature.tabularFigures()];

const _idMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'Mei',
  'Jun',
  'Jul',
  'Agu',
  'Sep',
  'Okt',
  'Nov',
  'Des',
];

String formatShortDate(DateTime value) {
  final local = value.toLocal();
  return '${local.day} ${_idMonths[local.month - 1]} ${local.year}';
}

String formatRelativeDayHeader(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(local.year, local.month, local.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Hari ini, ${local.day} ${_idMonths[local.month - 1]}';
  if (diff == 1) return 'Kemarin, ${local.day} ${_idMonths[local.month - 1]}';
  if (local.year == now.year) {
    return '${local.day} ${_idMonths[local.month - 1]}';
  }
  return '${local.day} ${_idMonths[local.month - 1]} ${local.year}';
}

String currentMonthParam([DateTime? reference]) {
  final now = (reference ?? DateTime.now()).toLocal();
  final mm = now.month.toString().padLeft(2, '0');
  return '${now.year}-$mm';
}

String formatMonthLabel(String monthParam) {
  final parts = monthParam.split('-');
  if (parts.length != 2) return monthParam;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  if (year == null || month == null || month < 1 || month > 12) {
    return monthParam;
  }
  return '${_idMonths[month - 1]} $year';
}

String stepMonthParam(String monthParam, int deltaMonths) {
  final parts = monthParam.split('-');
  if (parts.length != 2) return currentMonthParam();
  final year = int.tryParse(parts[0]) ?? DateTime.now().year;
  final month = int.tryParse(parts[1]) ?? DateTime.now().month;
  final target = DateTime(year, month + deltaMonths, 1);
  return '${target.year}-${target.month.toString().padLeft(2, '0')}';
}

/// Resolves an account's owner label from explicit [ownerLabel] or parenthetical
/// convention like "BCA (Azhar)" / "Jago (Lita)".
String formatThousands(String rawDigits) {
  final digits = rawDigits.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return '';
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write('.');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

String? effectiveAccountOwner(LedgerAccount account) {
  final explicit = account.ownerLabel?.trim();
  if (explicit != null && explicit.isNotEmpty) return explicit;
  final match = RegExp(r'\(([^()]{2,24})\)\s*$').firstMatch(account.name);
  if (match != null) return match.group(1)!.trim();
  return null;
}

String accountKindLabel(String kind) => switch (kind) {
  'cash' => 'Tunai',
  'bank' => 'Bank',
  'ewallet' => 'Dompet digital',
  'credit_card' => 'Kartu kredit',
  'budget_envelope' => 'Amplop anggaran',
  'investment' => 'Investasi',
  'foreign_currency' => 'Mata uang asing',
  'physical_asset' => 'Aset fisik',
  'loan' => 'Pinjaman',
  _ => 'Lainnya',
};

int accountKindOrder(String kind) => switch (kind) {
  'bank' => 0,
  'cash' => 1,
  'ewallet' => 2,
  'budget_envelope' => 3,
  'foreign_currency' => 4,
  'investment' => 5,
  'physical_asset' => 6,
  'credit_card' => 7,
  'loan' => 8,
  _ => 9,
};

IconData accountKindIcon(String kind) => switch (kind) {
  'bank' => Icons.account_balance_outlined,
  'cash' => Icons.payments_outlined,
  'ewallet' => Icons.wallet_outlined,
  'budget_envelope' => Icons.savings_outlined,
  'investment' => Icons.trending_up,
  'physical_asset' => Icons.home_work_outlined,
  'loan' || 'credit_card' => Icons.credit_card,
  'foreign_currency' => Icons.currency_exchange,
  _ => Icons.account_balance_wallet_outlined,
};

String transactionTypeLabel(String type) => switch (type) {
  'income' => 'Pemasukan',
  'expense' => 'Pengeluaran',
  'transfer' => 'Pindah dana',
  'opening_balance' => 'Saldo awal',
  'refund' => 'Pengembalian',
  'adjustment' => 'Koreksi saldo',
  'reversal' => 'Pembatalan',
  'debt_payment' => 'Bayar utang',
  'debt_receipt' => 'Terima piutang',
  'debt_drawdown' => 'Pencairan utang',
  _ => type,
};

IconData transactionTypeIcon(String type) => switch (type) {
  'income' || 'refund' => Icons.south_west,
  'expense' => Icons.north_east,
  'transfer' => Icons.swap_horiz,
  'debt_payment' ||
  'debt_receipt' ||
  'debt_drawdown' => Icons.handshake_outlined,
  'adjustment' || 'opening_balance' => Icons.tune,
  'reversal' => Icons.undo,
  _ => Icons.receipt_long_outlined,
};

/// Clean, searchable grouped account picker so choosing from 20+ accounts
/// (banks, cash, Jago pockets) takes two taps instead of scrolling a dropdown.
Future<LedgerAccount?> showAccountPickerSheet(
  BuildContext context, {
  required List<LedgerAccount> accounts,
  String? selectedId,
  String title = 'Pilih akun',
  Map<String, Money> balances = const {},
  bool allowAll = false,
  String allLabel = 'Semua akun',
}) async {
  final picked = await _showPicker(
    context,
    accounts: accounts,
    selectedId: selectedId,
    title: title,
    balances: balances,
    allowAll: allowAll,
    allLabel: allLabel,
  );
  return picked as LedgerAccount?;
}

/// Where money moved out of an account lands: another account, or a debt
/// the household owes, which the move pays down.
class TransferTarget {
  const TransferTarget.account(LedgerAccount this.account) : debt = null;
  const TransferTarget.debt(DebtItem this.debt) : account = null;

  final LedgerAccount? account;
  final DebtItem? debt;
}

/// Account picker that also lists active payable debts, so paying down a
/// debt is chosen the same way as moving money between accounts.
Future<TransferTarget?> showTransferTargetSheet(
  BuildContext context, {
  required List<LedgerAccount> accounts,
  required List<DebtItem> debts,
  String? selectedAccountId,
  String? selectedDebtId,
  Map<String, Money> balances = const {},
  String title = 'Pindah ke',
}) async {
  final picked = await _showPicker(
    context,
    accounts: accounts,
    debts: debts,
    selectedId: selectedAccountId,
    selectedDebtId: selectedDebtId,
    title: title,
    balances: balances,
  );
  return switch (picked) {
    LedgerAccount a => TransferTarget.account(a),
    DebtItem d => TransferTarget.debt(d),
    _ => null,
  };
}

Future<Object?> _showPicker(
  BuildContext context, {
  required List<LedgerAccount> accounts,
  List<DebtItem> debts = const [],
  String? selectedId,
  String? selectedDebtId,
  required String title,
  Map<String, Money> balances = const {},
  bool allowAll = false,
  String allLabel = 'Semua akun',
}) {
  return showModalBottomSheet<Object?>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _AccountPickerSheet(
      accounts: accounts,
      debts: debts,
      selectedId: selectedId,
      selectedDebtId: selectedDebtId,
      title: title,
      balances: balances,
      allowAll: allowAll,
      allLabel: allLabel,
    ),
  );
}

/// Sentinel used when [allowAll] is true and the user chooses "Semua akun".
const kAllAccountsSentinel = LedgerAccount(
  id: '__all__',
  name: 'Semua akun',
  kind: 'other',
  currency: 'IDR',
);

class _AccountPickerSheet extends StatefulWidget {
  const _AccountPickerSheet({
    required this.accounts,
    required this.debts,
    required this.selectedId,
    required this.selectedDebtId,
    required this.title,
    required this.balances,
    required this.allowAll,
    required this.allLabel,
  });

  final List<LedgerAccount> accounts;
  final List<DebtItem> debts;
  final String? selectedId;
  final String? selectedDebtId;
  final String title;
  final Map<String, Money> balances;
  final bool allowAll;
  final String allLabel;

  @override
  State<_AccountPickerSheet> createState() => _AccountPickerSheetState();
}

class _AccountPickerSheetState extends State<_AccountPickerSheet> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final filtered =
        widget.accounts
            .where(
              (a) =>
                  query.isEmpty ||
                  a.name.toLowerCase().contains(query) ||
                  accountKindLabel(a.kind).toLowerCase().contains(query) ||
                  a.currency.toLowerCase().contains(query),
            )
            .toList()
          ..sort((a, b) {
            final byKind = accountKindOrder(
              a.kind,
            ).compareTo(accountKindOrder(b.kind));
            if (byKind != 0) return byKind;
            return a.name.toLowerCase().compareTo(b.name.toLowerCase());
          });
    final filteredDebts = widget.debts
        .where(
          (d) =>
              query.isEmpty ||
              d.name.toLowerCase().contains(query) ||
              d.counterparty.toLowerCase().contains(query),
        )
        .toList();

    final grouped = <String, List<LedgerAccount>>{};
    for (final account in filtered) {
      grouped.putIfAbsent(account.kind, () => []).add(account);
    }

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, controller) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Tutup',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            if (widget.accounts.length + widget.debts.length > 5)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: widget.debts.isEmpty
                        ? 'Cari nama bank atau kantong...'
                        : 'Cari akun atau utang...',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Hapus pencarian',
                            onPressed: () {
                              _search.clear();
                              setState(() {});
                            },
                            icon: const Icon(Icons.clear, size: 18),
                          ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
            const Divider(height: 1, color: AppColors.hairline),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                children: [
                  if (widget.allowAll && query.isEmpty) ...[
                    _AccountOptionTile(
                      icon: Icons.layers_outlined,
                      title: widget.allLabel,
                      subtitle: 'Tampilkan transaksi dari semua akun',
                      selected: widget.selectedId == null,
                      onTap: () => Navigator.pop(context, kAllAccountsSentinel),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (filteredDebts.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 4, 4, 6),
                      child: Text(
                        'Bayar utang',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.mutedInk,
                        ),
                      ),
                    ),
                    for (final debt in filteredDebts)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: _AccountOptionTile(
                          icon: Icons.handshake_outlined,
                          title: debt.name,
                          subtitle: 'Utang ke ${debt.counterparty}',
                          trailing: 'Sisa ${debt.remaining.compact}',
                          selected: debt.id == widget.selectedDebtId,
                          onTap: () => Navigator.pop(context, debt),
                        ),
                      ),
                  ],
                  if (filtered.isEmpty && filteredDebts.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          'Tidak ada akun yang cocok dengan pencarianmu.',
                          style: TextStyle(color: AppColors.mutedInk),
                        ),
                      ),
                    )
                  else
                    for (final entry in grouped.entries) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                        child: Text(
                          accountKindLabel(entry.key),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.mutedInk,
                          ),
                        ),
                      ),
                      for (final account in entry.value)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _AccountOptionTile(
                            icon: accountKindIcon(account.kind),
                            title: account.name,
                            subtitle: account.isArchived
                                ? '${account.currency} · Diarsipkan'
                                : account.currency,
                            trailing: widget.balances[account.id]?.format(),
                            selected: account.id == widget.selectedId,
                            onTap: () => Navigator.pop(context, account),
                          ),
                        ),
                    ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountOptionTile extends StatelessWidget {
  const _AccountOptionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? trailing;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? FinanceColors.sage : AppColors.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? AppColors.forest : Colors.transparent,
          width: selected ? 1.4 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 20, color: AppColors.forest),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: AppColors.ink,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.mutedInk,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                Text(
                  trailing!,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: FinanceColors.slate,
                    fontFeatures: tabularNumbers,
                  ),
                ),
              ],
              if (selected) ...[
                const SizedBox(width: 8),
                const Icon(Icons.check, size: 18, color: AppColors.forest),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
