import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'api/auth_repository.dart';
import 'api/models.dart';
import 'finance/finance_tokens.dart';
import 'finance/quick_record_sheet.dart';
import 'finance/transaction_detail_sheet.dart';
import 'main.dart';

enum LedgerView { all, accounts, history }

class LedgerScreen extends StatefulWidget {
  const LedgerScreen({
    super.key,
    required this.auth,
    this.view = LedgerView.all,
    this.initialAccountId,
    this.initialCategoryId,
    this.initialMonth,
    this.onOpenAccountHistory,
  });

  final AuthRepository auth;
  final LedgerView view;
  final String? initialAccountId;
  final String? initialCategoryId;
  final String? initialMonth;
  final ValueChanged<String>? onOpenAccountHistory;

  @override
  State<LedgerScreen> createState() => _LedgerScreenState();
}

class _LedgerData {
  const _LedgerData(
    this.dashboard,
    this.accounts,
    this.categories,
    this.history,
  );
  final Dashboard dashboard;
  final List<LedgerAccount> accounts;
  final List<SpendingCategory> categories;
  final LedgerHistory history;
}

class _LedgerScreenState extends State<LedgerScreen> {
  late Future<_LedgerData> _future;
  final List<LedgerEntry> _older = [];
  final TextEditingController _search = TextEditingController();
  Timer? _searchDebounce;

  String? _filterAccountId;
  String? _filterCategoryId;
  String? _filterType;
  String? _filterMonth;
  String? _filterOwner;
  String _searchQuery = '';
  bool _showArchived = false;
  bool _exportingCsv = false;

  String? _cursor;
  bool _hasLoadedPage = false;
  bool _loadingMore = false;
  String? _pageError;

  bool get _canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(widget.auth.session?.household?.role);

  @override
  void initState() {
    super.initState();
    _filterAccountId = widget.initialAccountId;
    _filterCategoryId = widget.initialCategoryId;
    _filterMonth = widget.initialMonth;
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant LedgerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    var changed = false;
    if (widget.initialAccountId != oldWidget.initialAccountId &&
        widget.initialAccountId != _filterAccountId) {
      _filterAccountId = widget.initialAccountId;
      changed = true;
    }
    if (widget.initialCategoryId != oldWidget.initialCategoryId &&
        widget.initialCategoryId != _filterCategoryId) {
      _filterCategoryId = widget.initialCategoryId;
      changed = true;
    }
    if (widget.initialMonth != oldWidget.initialMonth &&
        widget.initialMonth != _filterMonth) {
      _filterMonth = widget.initialMonth;
      changed = true;
    }
    if (changed) _refresh();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<_LedgerData> _load() async {
    final results = await Future.wait<Object>([
      widget.auth.dashboard(),
      widget.auth.accounts(includeArchived: true),
      widget.auth.categories(),
      widget.auth.transactions(
        accountId: _filterAccountId,
        categoryId: _filterCategoryId,
        transactionType: _filterType,
        month: _filterMonth,
        query: _searchQuery.isEmpty ? null : _searchQuery,
      ),
    ]);
    return _LedgerData(
      results[0] as Dashboard,
      results[1] as List<LedgerAccount>,
      results[2] as List<SpendingCategory>,
      results[3] as LedgerHistory,
    );
  }

  Future<void> _refresh() async {
    final next = _load();
    setState(() {
      _future = next;
      _older.clear();
      _cursor = null;
      _hasLoadedPage = false;
      _pageError = null;
    });
    await next.then<void>((_) {}).catchError((Object _) {});
  }

  Future<void> _loadMore(String cursor) async {
    if (_loadingMore) return;
    setState(() {
      _loadingMore = true;
      _pageError = null;
    });
    try {
      final page = await widget.auth.transactions(
        cursor: cursor,
        accountId: _filterAccountId,
        categoryId: _filterCategoryId,
        transactionType: _filterType,
        month: _filterMonth,
        query: _searchQuery.isEmpty ? null : _searchQuery,
      );
      if (!mounted) return;
      setState(() {
        _older.addAll(page.items);
        _cursor = page.nextCursor;
        _hasLoadedPage = true;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pageError = describeAuthError(error);
        _loadingMore = false;
      });
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final trimmed = value.trim();
      if (trimmed != _searchQuery) {
        _searchQuery = trimmed;
        _refresh();
      }
    });
  }

  Future<void> _addAccount() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _AccountSheet(
        auth: widget.auth,
        baseCurrency: widget.auth.session?.household?.baseCurrency ?? 'IDR',
      ),
    );
    if (saved == true) await _refresh();
  }

  Future<void> _openAccountDetail(
    LedgerAccount account,
    AccountBalance? balance,
    List<LedgerAccount> allAccounts,
  ) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _AccountDetailSheet(
        auth: widget.auth,
        account: account,
        balance: balance,
        allAccounts: allAccounts,
        canWrite: _canWrite,
      ),
    );
    if (!mounted || result == null) return;
    if (result == 'view_history') {
      if (widget.onOpenAccountHistory != null) {
        widget.onOpenAccountHistory!(account.id);
      } else {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => LedgerScreen(
              auth: widget.auth,
              view: LedgerView.history,
              initialAccountId: account.id,
            ),
          ),
        );
        if (mounted) await _refresh();
      }
      return;
    }
    await _refresh();
  }

  Future<void> _openEntry(
    LedgerEntry entry,
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories,
  ) async {
    final changed = await showTransactionDetailSheet(
      context,
      repository: widget.auth,
      entry: entry,
      accounts: accounts,
      categories: categories,
      canWrite: _canWrite,
    );
    if (changed && mounted) await _refresh();
  }

  Future<void> _exportCsv() async {
    if (_exportingCsv) return;
    setState(() => _exportingCsv = true);
    try {
      final csv = await widget.auth.exportTransactionsCsv(
        accountId: _filterAccountId,
        categoryId: _filterCategoryId,
        transactionType: _filterType,
        month: _filterMonth,
        query: _searchQuery.isEmpty ? null : _searchQuery,
      );
      final dir = await getTemporaryDirectory();
      final name = 'rumpun-transaksi-${_filterMonth ?? 'semua'}.csv';
      final file = File('${dir.path}/$name');
      await file.writeAsString(csv);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/csv')],
          text: 'Ekspor transaksi Rumpun (${_filterMonth ?? 'semua'})',
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(describeAuthError(e))));
      }
    } finally {
      if (mounted) setState(() => _exportingCsv = false);
    }
  }

  Future<void> _togglePin(LedgerAccount account) async {
    try {
      await widget.auth.updateAccount(
        accountId: account.id,
        isPinned: !account.isPinned,
      );
      if (mounted) await _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(describeAuthError(e))));
      }
    }
  }

  Future<void> _pickCategoryFilter(List<SpendingCategory> categories) async {
    final chosen = await showModalBottomSheet<String?>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.85,
        builder: (context, controller) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Filter kategori',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Tutup',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: AppColors.hairline),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    selected: _filterCategoryId == null,
                    selectedTileColor: FinanceColors.sage,
                    title: const Text('Semua kategori'),
                    onTap: () => Navigator.pop(ctx, '__all__'),
                  ),
                  for (final c in categories)
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      selected: _filterCategoryId == c.id,
                      selectedTileColor: FinanceColors.sage,
                      title: Text(c.name),
                      subtitle: Text(
                        c.type == 'income' ? 'Pemasukan' : 'Pengeluaran',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onTap: () => Navigator.pop(ctx, c.id),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _filterCategoryId = chosen == '__all__' ? null : chosen;
    });
    await _refresh();
  }

  Future<void> _restoreAccount(LedgerAccount account) async {
    await widget.auth.updateAccount(accountId: account.id, status: 'active');
    if (mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final standalone =
        widget.view == LedgerView.all ||
        (widget.view == LedgerView.history &&
            widget.onOpenAccountHistory == null &&
            widget.initialAccountId != null);

    return Scaffold(
      backgroundColor: AppColors.paper,
      appBar: standalone
          ? AppBar(
              backgroundColor: AppColors.paper,
              title: Text(
                widget.view == LedgerView.history
                    ? 'Riwayat akun'
                    : 'Akun & catatan',
              ),
            )
          : null,
      body: FutureBuilder<_LedgerData>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const DataStateView(
              icon: Icons.account_balance_wallet_outlined,
              title: 'Membuka catatan',
              message: 'Akun dan riwayat rumah tangga sedang dimuat.',
              loading: true,
            );
          }
          if (snapshot.hasError) {
            return DataStateView(
              icon: Icons.cloud_off_outlined,
              title: 'Catatan belum dapat dibuka',
              message: describeAuthError(snapshot.error!),
              actionLabel: 'Coba lagi',
              onAction: _refresh,
            );
          }
          final data = snapshot.data!;
          final activeAccounts = data.accounts
              .where((a) => !a.isArchived)
              .toList();
          final archivedAccounts = data.accounts
              .where((a) => a.isArchived)
              .toList();
          final balances = {
            for (final a in data.dashboard.holdings) a.accountId: a,
          };
          final moneyBalances = {
            for (final a in data.dashboard.holdings) a.accountId: a.balance,
          };
          final accountNames = {for (final a in data.accounts) a.id: a.name};
          final entries = [...data.history.items, ..._older];
          final nextCursor = _hasLoadedPage ? _cursor : data.history.nextCursor;

          return RefreshIndicator(
            color: AppColors.forest,
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
              children: [
                if (widget.view != LedgerView.history)
                  ..._buildAccountsSection(
                    context,
                    activeAccounts: activeAccounts,
                    archivedAccounts: archivedAccounts,
                    allAccounts: data.accounts,
                    balances: balances,
                  ),
                if (widget.view != LedgerView.accounts)
                  ..._buildHistorySection(
                    context,
                    entries: entries,
                    summary: data.history.summary,
                    baseCurrency: data.dashboard.household.baseCurrency,
                    nextCursor: nextCursor,
                    allAccounts: data.accounts,
                    categories: data.categories,
                    moneyBalances: moneyBalances,
                    accountNames: accountNames,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _buildAccountsSection(
    BuildContext context, {
    required List<LedgerAccount> activeAccounts,
    required List<LedgerAccount> archivedAccounts,
    required List<LedgerAccount> allAccounts,
    required Map<String, AccountBalance> balances,
  }) {
    final owners = <String>{};
    for (final a in activeAccounts) {
      final owner = effectiveAccountOwner(a);
      if (owner != null) owners.add(owner);
    }
    final sortedOwners = owners.toList()..sort();
    if (_filterOwner != null && !owners.contains(_filterOwner)) {
      _filterOwner = null;
    }

    final visibleActive = _filterOwner == null
        ? activeAccounts
        : activeAccounts
              .where((a) => effectiveAccountOwner(a) == _filterOwner)
              .toList();

    final pinnedAccounts = visibleActive.where((a) => a.isPinned).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final regularAccounts = visibleActive.where((a) => !a.isPinned).toList()
      ..sort((a, b) {
        final byKind = accountKindOrder(
          a.kind,
        ).compareTo(accountKindOrder(b.kind));
        if (byKind != 0) return byKind;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    final grouped = <String, List<LedgerAccount>>{};
    for (final account in regularAccounts) {
      grouped.putIfAbsent(account.kind, () => []).add(account);
    }

    return [
      Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Akun dan aset',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 4),
                const Text(
                  'Ketuk akun untuk melihat 5 transaksi terakhir, sematkan favorit, atau kelola akun.',
                  style: TextStyle(
                    color: AppColors.mutedInk,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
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
          onPressed: _addAccount,
          icon: const Icon(Icons.add, size: 20),
          label: const Text(
            'Tambah akun atau aset',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
      if (sortedOwners.length >= 2) ...[
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _FilterPill(
                label: 'Semua (${activeAccounts.length})',
                active: _filterOwner == null,
                onTap: () => setState(() => _filterOwner = null),
              ),
              const SizedBox(width: 8),
              for (final owner in sortedOwners) ...[
                _FilterPill(
                  label: owner,
                  active: _filterOwner == owner,
                  onTap: () => setState(
                    () => _filterOwner = _filterOwner == owner ? null : owner,
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
      ],
      const SizedBox(height: 16),
      if (visibleActive.isEmpty)
        const _LedgerNote(
          'Belum ada akun. Tambahkan tempat uang atau aset untuk mulai mencatat.',
        )
      else ...[
        if (pinnedAccounts.isNotEmpty) ...[
          _AccountKindGroupCard(
            kind: 'pinned',
            customTitle: 'Favorit',
            accounts: pinnedAccounts,
            balances: balances,
            onTapAccount: (account) =>
                _openAccountDetail(account, balances[account.id], allAccounts),
            onTogglePin: _togglePin,
          ),
          const SizedBox(height: 14),
        ],
        for (final entry in grouped.entries) ...[
          _AccountKindGroupCard(
            kind: entry.key,
            accounts: entry.value,
            balances: balances,
            onTapAccount: (account) =>
                _openAccountDetail(account, balances[account.id], allAccounts),
            onTogglePin: _togglePin,
          ),
          const SizedBox(height: 14),
        ],
      ],
      if (archivedAccounts.isNotEmpty) ...[
        const SizedBox(height: 6),
        Material(
          color: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: AppColors.hairline),
          ),
          child: Column(
            children: [
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                leading: const Icon(
                  Icons.archive_outlined,
                  color: AppColors.mutedInk,
                ),
                title: Text(
                  'Akun diarsipkan (${archivedAccounts.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                trailing: Icon(
                  _showArchived ? Icons.expand_less : Icons.expand_more,
                ),
                onTap: () => setState(() => _showArchived = !_showArchived),
              ),
              if (_showArchived) ...[
                const Divider(height: 1, color: AppColors.hairline),
                for (final account in archivedAccounts)
                  ListTile(
                    title: Text(account.name),
                    subtitle: Text(
                      '${accountKindLabel(account.kind)} · ${account.currency}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: _canWrite
                        ? TextButton(
                            onPressed: () => _restoreAccount(account),
                            child: const Text('Pulihkan'),
                          )
                        : null,
                  ),
              ],
            ],
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildHistorySection(
    BuildContext context, {
    required List<LedgerEntry> entries,
    required LedgerSummary? summary,
    required String baseCurrency,
    required String? nextCursor,
    required List<LedgerAccount> allAccounts,
    required List<SpendingCategory> categories,
    required Map<String, Money> moneyBalances,
    required Map<String, String> accountNames,
  }) {
    final activeAccount = _filterAccountId == null
        ? null
        : allAccounts.where((a) => a.id == _filterAccountId).firstOrNull;
    final activeCategory = _filterCategoryId == null
        ? null
        : categories.where((c) => c.id == _filterCategoryId).firstOrNull;
    final hasAnyFilter =
        _filterAccountId != null ||
        _filterCategoryId != null ||
        _filterType != null ||
        _filterMonth != null ||
        _searchQuery.isNotEmpty;

    final groupedByDay = <String, List<LedgerEntry>>{};
    for (final entry in entries) {
      final key = formatRelativeDayHeader(entry.occurredAt);
      groupedByDay.putIfAbsent(key, () => []).add(entry);
    }

    final summaryCurrency = activeAccount?.currency ?? baseCurrency;
    final minorUnit = defaultMinorUnit(summaryCurrency);
    final sumIncome = Money(
      atomic: summary?.incomeByCurrency[summaryCurrency] ?? 0,
      currency: summaryCurrency,
      minorUnit: minorUnit,
    );
    final sumExpense = Money(
      atomic: summary?.expenseByCurrency[summaryCurrency] ?? 0,
      currency: summaryCurrency,
      minorUnit: minorUnit,
    );
    final sumNet = Money(
      atomic: summary?.netByCurrency[summaryCurrency] ?? 0,
      currency: summaryCurrency,
      minorUnit: minorUnit,
    );

    return [
      if (widget.view == LedgerView.all) const SizedBox(height: 24),
      Row(
        children: [
          if (_filterMonth != null) ...[
            IconButton(
              tooltip: 'Bulan sebelumnya',
              onPressed: () {
                setState(
                  () => _filterMonth = stepMonthParam(_filterMonth!, -1),
                );
                _refresh();
              },
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  setState(() => _filterMonth = null);
                  _refresh();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: FinanceColors.sage,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        formatMonthLabel(_filterMonth!),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.forest,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(
                        Icons.close,
                        size: 16,
                        color: AppColors.forest,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Bulan berikutnya',
              onPressed: () {
                setState(() => _filterMonth = stepMonthParam(_filterMonth!, 1));
                _refresh();
              },
              icon: const Icon(Icons.chevron_right),
            ),
          ] else
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  setState(() => _filterMonth = currentMonthParam());
                  _refresh();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.calendar_month_outlined,
                        size: 18,
                        color: AppColors.forest,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Semua bulan · ketuk untuk pilih bulan',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: 'Ekspor CSV',
            onPressed: _exportingCsv ? null : _exportCsv,
            icon: _exportingCsv
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_outlined, color: AppColors.forest),
          ),
        ],
      ),
      const SizedBox(height: 10),
      if (summary != null && summary.totalCount > 0) ...[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Row(
            children: [
              Expanded(
                child: _SummaryMiniStat(
                  label: 'Masuk',
                  value: sumIncome.format(),
                  color: AppColors.forest,
                ),
              ),
              Expanded(
                child: _SummaryMiniStat(
                  label: 'Keluar',
                  value: sumExpense.format(),
                  color: AppColors.deepClay,
                ),
              ),
              Expanded(
                child: _SummaryMiniStat(
                  label: 'Selisih',
                  value: sumNet.format(signed: true),
                  color: sumNet.atomic >= 0
                      ? AppColors.forest
                      : AppColors.deepClay,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
      ],
      TextField(
        controller: _search,
        onChanged: _onSearchChanged,
        decoration: InputDecoration(
          hintText: 'Cari transaksi (mis. Bayar Rumah, Makan)...',
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Hapus pencarian',
                  onPressed: () {
                    _search.clear();
                    _searchQuery = '';
                    _refresh();
                  },
                  icon: const Icon(Icons.clear, size: 18),
                ),
          filled: true,
          fillColor: AppColors.surface,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
        ),
      ),
      const SizedBox(height: 10),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _FilterPill(
              icon: activeAccount == null
                  ? Icons.account_balance_wallet_outlined
                  : accountKindIcon(activeAccount.kind),
              label: activeAccount?.name ?? 'Semua akun',
              active: activeAccount != null,
              onTap: () async {
                final picked = await showAccountPickerSheet(
                  context,
                  accounts: allAccounts,
                  selectedId: _filterAccountId,
                  balances: moneyBalances,
                  allowAll: true,
                  title: 'Filter berdasarkan akun',
                );
                if (picked == null || !mounted) return;
                setState(() {
                  _filterAccountId = picked.id == kAllAccountsSentinel.id
                      ? null
                      : picked.id;
                });
                await _refresh();
              },
              onClear: activeAccount == null
                  ? null
                  : () {
                      setState(() => _filterAccountId = null);
                      _refresh();
                    },
            ),
            const SizedBox(width: 8),
            _FilterPill(
              icon: Icons.category_outlined,
              label: activeCategory?.name ?? 'Kategori',
              active: activeCategory != null,
              onTap: () => _pickCategoryFilter(categories),
              onClear: activeCategory == null
                  ? null
                  : () {
                      setState(() => _filterCategoryId = null);
                      _refresh();
                    },
            ),
            const SizedBox(width: 8),
            for (final (value, label) in const [
              ('expense', 'Keluar'),
              ('income', 'Masuk'),
              ('transfer', 'Pindah'),
              ('debt', 'Utang'),
            ]) ...[
              _FilterPill(
                label: label,
                active: _filterType == value,
                onTap: () {
                  setState(() {
                    _filterType = _filterType == value ? null : value;
                  });
                  _refresh();
                },
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
      if (hasAnyFilter) ...[
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                'Menampilkan ${entries.length} transaksi${nextCursor != null ? '+' : ''}',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.mutedInk,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                _search.clear();
                setState(() {
                  _filterAccountId = null;
                  _filterCategoryId = null;
                  _filterType = null;
                  _filterMonth = null;
                  _searchQuery = '';
                });
                _refresh();
              },
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 36),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('Reset filter'),
            ),
          ],
        ),
      ] else
        const SizedBox(height: 14),
      if (entries.isEmpty)
        _LedgerNote(
          hasAnyFilter
              ? 'Tidak ada transaksi yang cocok dengan filter ini. Coba ubah atau reset filter.'
              : 'Belum ada transaksi. Tekan Catat untuk mencatat transaksi pertama.',
        )
      else
        for (final dayGroup in groupedByDay.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
            child: Text(
              dayGroup.key,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.mutedInk,
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.hairline),
            ),
            child: Column(
              children: [
                for (var i = 0; i < dayGroup.value.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 1,
                      indent: 62,
                      endIndent: 14,
                      color: AppColors.hairline,
                    ),
                  _HistoryRow(
                    entry: dayGroup.value[i],
                    accountNames: accountNames,
                    focusedAccountId: _filterAccountId,
                    onTap: () =>
                        _openEntry(dayGroup.value[i], allAccounts, categories),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
      if (_pageError != null) ...[
        const SizedBox(height: 8),
        Text(_pageError!, style: const TextStyle(color: AppColors.deepClay)),
      ],
      if (nextCursor != null)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: OutlinedButton(
            onPressed: _loadingMore ? null : () => _loadMore(nextCursor),
            child: Text(
              _loadingMore ? 'Memuat transaksi...' : 'Tampilkan lebih lama',
            ),
          ),
        ),
    ];
  }
}

class _SummaryMiniStat extends StatelessWidget {
  const _SummaryMiniStat({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: AppColors.mutedInk,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: color,
            fontFeatures: tabularNumbers,
          ),
        ),
      ],
    );
  }
}

class _AccountKindGroupCard extends StatelessWidget {
  const _AccountKindGroupCard({
    required this.kind,
    this.customTitle,
    required this.accounts,
    required this.balances,
    required this.onTapAccount,
    this.onTogglePin,
  });

  final String kind;
  final String? customTitle;
  final List<LedgerAccount> accounts;
  final Map<String, AccountBalance> balances;
  final ValueChanged<LedgerAccount> onTapAccount;
  final ValueChanged<LedgerAccount>? onTogglePin;

  @override
  Widget build(BuildContext context) {
    final canValue = const {
      'investment',
      'physical_asset',
      'other',
    }.contains(kind);
    // Compute subtotal if all accounts in this group share one currency.
    final currencies = {for (final a in accounts) a.currency};
    Money? groupTotal;
    if (currencies.length == 1) {
      final cur = currencies.first;
      final minor = accounts.first.minorUnit;
      final sum = accounts.fold<int>(
        0,
        (acc, a) => acc + (balances[a.id]?.balance.atomic ?? 0),
      );
      groupTotal = Money(atomic: sum, currency: cur, minorUnit: minor);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                '${customTitle ?? accountKindLabel(kind)} (${accounts.length})',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.mutedInk,
                ),
              ),
              if (groupTotal != null)
                Text(
                  groupTotal.format(),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: FinanceColors.slate,
                    fontFeatures: tabularNumbers,
                  ),
                ),
            ],
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            children: [
              for (var i = 0; i < accounts.length; i++) ...[
                if (i > 0)
                  const Divider(
                    height: 1,
                    indent: 58,
                    endIndent: 14,
                    color: AppColors.hairline,
                  ),
                _AccountListRow(
                  account: accounts[i],
                  balance: balances[accounts[i].id],
                  canValue:
                      canValue ||
                      const {
                        'investment',
                        'physical_asset',
                        'other',
                      }.contains(accounts[i].kind),
                  onTap: () => onTapAccount(accounts[i]),
                  onTogglePin: onTogglePin == null
                      ? null
                      : () => onTogglePin!(accounts[i]),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _AccountListRow extends StatelessWidget {
  const _AccountListRow({
    required this.account,
    required this.balance,
    required this.canValue,
    required this.onTap,
    this.onTogglePin,
  });

  final LedgerAccount account;
  final AccountBalance? balance;
  final bool canValue;
  final VoidCallback onTap;
  final VoidCallback? onTogglePin;

  @override
  Widget build(BuildContext context) {
    final subtitleParts = <String>[
      account.currency,
      if (balance?.quantity != null)
        '${_trimQuantity(balance!.quantity!)} ${account.unit ?? ''}'.trim(),
      if (account.transactionCount > 0) '${account.transactionCount} catatan',
    ];

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: FinanceColors.sage,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                accountKindIcon(account.kind),
                size: 20,
                color: AppColors.forest,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (account.isPinned) ...[
                        const Icon(
                          Icons.star,
                          size: 14,
                          color: AppColors.deepClay,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          account.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14.5,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    style: const TextStyle(
                      color: AppColors.mutedInk,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: Text(
                canValue && balance?.valuedAt == null
                    ? 'Belum dinilai'
                    : balance?.balance.format() ?? 'Rp 0',
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14.5,
                  color: (balance?.balance.atomic ?? 0) < 0
                      ? AppColors.deepClay
                      : FinanceColors.slate,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.chevron_right,
              size: 18,
              color: AppColors.mutedInk,
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.accountNames,
    required this.onTap,
    this.focusedAccountId,
  });

  final LedgerEntry entry;
  final Map<String, String> accountNames;
  final String? focusedAccountId;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final sourceName =
        entry.accountName ??
        (entry.accountId == null ? null : accountNames[entry.accountId]);
    final destName =
        entry.destinationAccountName ??
        (entry.destinationAccountId == null
            ? null
            : accountNames[entry.destinationAccountId]);

    // When viewing a specific account's history and this is a transfer INTO it,
    // display the incoming sign for clarity.
    final isTransferIn =
        entry.type == 'transfer' &&
        focusedAccountId != null &&
        entry.destinationAccountId == focusedAccountId;
    final sign = isTransferIn
        ? 1
        : entry.direction == 'out'
        ? -1
        : 1;
    final shownMoney = isTransferIn && entry.destinationAmount != null
        ? entry.destinationAmount!
        : entry.amount;

    final subtitleParts = <String>[
      if (entry.type == 'transfer' && sourceName != null && destName != null)
        '$sourceName -> $destName'
      else
        ?sourceName,
      entry.categoryName ?? transactionTypeLabel(entry.type),
    ];

    final isPositive = sign > 0;
    final iconBg = entry.type == 'transfer'
        ? FinanceColors.softSlate
        : isPositive
        ? FinanceColors.sage
        : AppColors.paper;
    final iconColor = entry.type == 'transfer'
        ? FinanceColors.slate
        : isPositive
        ? AppColors.forest
        : AppColors.deepClay;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                transactionTypeIcon(entry.type),
                size: 19,
                color: iconColor,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14.5,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.mutedInk,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                shownMoney.format(signed: true, sign: sign),
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14.5,
                  color: isPositive ? AppColors.forest : FinanceColors.slate,
                  fontFeatures: tabularNumbers,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
    this.icon,
    this.onClear,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final IconData? icon;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? FinanceColors.sage : AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: active ? AppColors.forest : AppColors.hairline,
          width: active ? 1.4 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 42),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 16,
                    color: active ? AppColors.forest : AppColors.mutedInk,
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? AppColors.forest : AppColors.ink,
                  ),
                ),
                if (onClear != null) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: onClear,
                    child: const Icon(
                      Icons.close,
                      size: 16,
                      color: AppColors.forest,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Account detail sheet shown when tapping an account in Akun & aset.
/// Displays balance, quick actions (Catat, Ubah saldo / Catat nilai, Ubah nama,
/// Hapus/Arsipkan), last 5 transactions, and a button to view full history.
class _AccountDetailSheet extends StatefulWidget {
  const _AccountDetailSheet({
    required this.auth,
    required this.account,
    required this.balance,
    required this.allAccounts,
    required this.canWrite,
  });

  final AuthRepository auth;
  final LedgerAccount account;
  final AccountBalance? balance;
  final List<LedgerAccount> allAccounts;
  final bool canWrite;

  @override
  State<_AccountDetailSheet> createState() => _AccountDetailSheetState();
}

class _AccountDetailSheetState extends State<_AccountDetailSheet> {
  late Future<LedgerHistory> _recentFuture;
  bool _changed = false;
  bool _hasPayableDebt = false;

  bool get _canValue => const {
    'investment',
    'physical_asset',
    'other',
  }.contains(widget.account.kind);

  @override
  void initState() {
    super.initState();
    _recentFuture = widget.auth.transactions(
      accountId: widget.account.id,
      limit: 5,
    );
    if (widget.canWrite && !_canValue) _loadPayableDebts();
  }

  Future<void> _loadPayableDebts() async {
    try {
      final list = await widget.auth.debts(
        direction: 'payable',
        status: 'active',
      );
      if (!mounted) return;
      setState(() {
        _hasPayableDebt = list.activeItems.any(
          (d) => d.isPayable && d.principal.currency == widget.account.currency,
        );
      });
    } catch (_) {
      // The action stays hidden; the rest of the sheet still works.
    }
  }

  Future<void> _payDebtFromHere() async {
    final saved = await showQuickRecordSheet(
      context,
      widget.auth,
      initialMode: 'transfer',
      initialAccountId: widget.account.id,
      preferDebtTarget: true,
    );
    if (saved && mounted) {
      _changed = true;
      Navigator.pop(context, 'changed');
    }
  }

  void _reloadRecent() {
    setState(() {
      _recentFuture = widget.auth.transactions(
        accountId: widget.account.id,
        limit: 5,
      );
    });
  }

  Future<void> _recordHere() async {
    final saved = await showQuickRecordSheet(
      context,
      widget.auth,
      initialAccountId: widget.account.id,
    );
    if (saved && mounted) {
      _changed = true;
      Navigator.pop(context, 'changed');
    }
  }

  Future<void> _adjustOrValue() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _canValue
          ? _ValuationSheet(
              auth: widget.auth,
              account: widget.account,
              canWrite: widget.canWrite,
            )
          : _BalanceSheet(
              auth: widget.auth,
              account: widget.account,
              current: widget.balance?.balance,
            ),
    );
    if (saved == true && mounted) {
      Navigator.pop(context, 'changed');
    }
  }

  Future<void> _togglePinnedHere() async {
    try {
      await widget.auth.updateAccount(
        accountId: widget.account.id,
        isPinned: !widget.account.isPinned,
      );
      if (mounted) Navigator.pop(context, 'changed');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(describeAuthError(e))));
      }
    }
  }

  Future<void> _renameAccount() async {
    final ctrl = TextEditingController(text: widget.account.name);
    final ownerCtrl = TextEditingController(
      text: widget.account.ownerLabel ?? '',
    );
    String? err;
    final renamed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: const Text('Ubah akun'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Nama akun'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ownerCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Pemilik (opsional)',
                  hintText: 'Mis. Azhar, Lita, Bersama',
                ),
              ),
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(err!, style: const TextStyle(color: AppColors.deepClay)),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () async {
                final text = ctrl.text.trim();
                final owner = ownerCtrl.text.trim();
                if (text.isEmpty) {
                  update(() => err = 'Nama tidak boleh kosong.');
                  return;
                }
                try {
                  await widget.auth.updateAccount(
                    accountId: widget.account.id,
                    name: text,
                    ownerLabel: owner.isEmpty ? null : owner,
                    clearOwnerLabel:
                        owner.isEmpty && widget.account.ownerLabel != null,
                  );
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  update(() => err = describeAuthError(e));
                }
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
    if (renamed == true && mounted) {
      Navigator.pop(context, 'changed');
    }
  }

  Future<void> _deleteAccount() async {
    final hasHistory = widget.account.transactionCount > 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(hasHistory ? 'Arsipkan akun ini?' : 'Hapus akun ini?'),
        content: Text(
          hasHistory
              ? '"${widget.account.name}" memiliki ${widget.account.transactionCount} catatan. Akun akan diarsipkan dan disembunyikan dari daftar aktif agar riwayat transaksi tetap utuh. Kamu bisa memulihkannya kapan saja.'
              : '"${widget.account.name}" belum memiliki transaksi dan akan dihapus permanen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(hasHistory ? 'Arsipkan' : 'Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.auth.deleteAccount(widget.account.id);
    if (mounted) Navigator.pop(context, 'changed');
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final balance = widget.balance;
    final accountNames = {for (final a in widget.allAccounts) a.id: a.name};

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.5,
      maxChildSize: 0.94,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: FinanceColors.sage,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  accountKindIcon(account.kind),
                  color: AppColors.forest,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      account.name,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    Text(
                      '${accountKindLabel(account.kind)} · ${account.currency}${account.unit == null ? '' : ' · ${account.unit}'}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.mutedInk,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: account.isPinned
                    ? 'Hapus dari favorit'
                    : 'Sematkan sebagai favorit',
                onPressed: _togglePinnedHere,
                icon: Icon(
                  account.isPinned ? Icons.star : Icons.star_border,
                  color: account.isPinned
                      ? AppColors.deepClay
                      : AppColors.mutedInk,
                ),
              ),
              IconButton(
                tooltip: 'Tutup',
                onPressed: () =>
                    Navigator.pop(context, _changed ? 'changed' : null),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: FinanceColors.sage,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _canValue ? 'Nilai terakhir' : 'Saldo tercatat',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.mutedInk,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _canValue && balance?.valuedAt == null
                      ? 'Belum dinilai'
                      : balance?.balance.format() ?? 'Rp 0',
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    color: FinanceColors.slate,
                    fontFeatures: tabularNumbers,
                  ),
                ),
                if (balance?.quantity != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${_trimQuantity(balance!.quantity!)} ${account.unit ?? ''}',
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.mutedInk,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (widget.canWrite) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!_canValue)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: FinanceColors.apricot,
                      foregroundColor: AppColors.deepClay,
                      minimumSize: const Size(48, 44),
                    ),
                    onPressed: _recordHere,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Catat'),
                  ),
                if (_hasPayableDebt)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 44),
                    ),
                    onPressed: _payDebtFromHere,
                    icon: const Icon(Icons.handshake_outlined, size: 18),
                    label: const Text('Bayar utang'),
                  ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 44),
                  ),
                  onPressed: _adjustOrValue,
                  icon: Icon(
                    _canValue ? Icons.show_chart : Icons.tune,
                    size: 18,
                  ),
                  label: Text(_canValue ? 'Catat nilai' : 'Ubah saldo'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 44),
                  ),
                  onPressed: _renameAccount,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Ubah nama'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.deepClay,
                    minimumSize: const Size(48, 44),
                  ),
                  onPressed: _deleteAccount,
                  icon: Icon(
                    account.transactionCount > 0
                        ? Icons.archive_outlined
                        : Icons.delete_outline,
                    size: 18,
                  ),
                  label: Text(
                    account.transactionCount > 0 ? 'Arsipkan' : 'Hapus',
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 22),
          Row(
            children: [
              Expanded(
                child: Text(
                  '5 transaksi terakhir',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, 'view_history'),
                child: const Text('Lihat semua'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FutureBuilder<LedgerHistory>(
            future: _recentFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: CircularProgressIndicator(color: AppColors.forest),
                  ),
                );
              }
              if (snapshot.hasError) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      describeAuthError(snapshot.error!),
                      style: const TextStyle(color: AppColors.deepClay),
                    ),
                    TextButton(
                      onPressed: _reloadRecent,
                      child: const Text('Coba lagi'),
                    ),
                  ],
                );
              }
              final items = snapshot.data!.items;
              if (items.isEmpty) {
                return const _LedgerNote('Belum ada transaksi pada akun ini.');
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.paper,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          if (i > 0)
                            const Divider(
                              height: 1,
                              indent: 62,
                              endIndent: 14,
                              color: AppColors.hairline,
                            ),
                          _HistoryRow(
                            entry: items[i],
                            accountNames: accountNames,
                            focusedAccountId: account.id,
                            onTap: () async {
                              final reversed = await showModalBottomSheet<bool>(
                                context: context,
                                isScrollControlled: true,
                                useSafeArea: true,
                                backgroundColor: AppColors.surface,
                                shape: const RoundedRectangleBorder(
                                  borderRadius: BorderRadius.vertical(
                                    top: Radius.circular(24),
                                  ),
                                ),
                                builder: (_) => _EntrySheet(
                                  auth: widget.auth,
                                  entry: items[i],
                                  accounts: widget.allAccounts,
                                  canWrite: widget.canWrite,
                                ),
                              );
                              if (reversed == true && mounted) {
                                _changed = true;
                                _reloadRecent();
                              }
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: () => Navigator.pop(context, 'view_history'),
                    icon: const Icon(Icons.history, size: 19),
                    label: const Text('Lihat semua riwayat akun ini'),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _LedgerNote extends StatelessWidget {
  const _LedgerNote(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: AppColors.hairline),
    ),
    child: Text(
      message,
      style: const TextStyle(color: AppColors.mutedInk, height: 1.4),
    ),
  );
}

String _formatDate(DateTime date) =>
    '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

String _trimQuantity(String value) => value.contains('.')
    ? value.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
    : value;

class _AccountSheet extends StatefulWidget {
  const _AccountSheet({required this.auth, required this.baseCurrency});
  final AuthRepository auth;
  final String baseCurrency;

  @override
  State<_AccountSheet> createState() => _AccountSheetState();
}

class _AccountSheetState extends State<_AccountSheet> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _currency = TextEditingController();
  final _unit = TextEditingController();
  final _precision = TextEditingController();
  String _kind = 'bank';
  bool _saving = false;
  String? _error;
  final _key = 'account-${DateTime.now().microsecondsSinceEpoch}';

  @override
  void initState() {
    super.initState();
    _currency.text = widget.baseCurrency;
  }

  @override
  void dispose() {
    _name.dispose();
    _currency.dispose();
    _unit.dispose();
    _precision.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.createAccount(
        name: _name.text.trim(),
        kind: _kind,
        currency: _currency.text.trim().toUpperCase(),
        minorUnit: _precision.text.trim().isEmpty
            ? null
            : int.parse(_precision.text.trim()),
        unit: _unit.text.trim().isEmpty ? null : _unit.text.trim(),
        idempotencyKey: _key,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      22,
      22,
      22,
      24 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Tambah akun atau aset',
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            'Simpan rekening, kantong anggaran, investasi, atau aset fisik pada tempatnya sendiri.',
            style: TextStyle(color: AppColors.mutedInk),
          ),
          const SizedBox(height: 20),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Nama akun atau aset'),
            validator: (value) =>
                (value ?? '').trim().isEmpty ? 'Tulis namanya.' : null,
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Bentuk'),
            items: [
              for (final kind in const [
                'bank',
                'cash',
                'ewallet',
                'budget_envelope',
                'foreign_currency',
                'investment',
                'physical_asset',
                'credit_card',
                'loan',
                'other',
              ])
                DropdownMenuItem(
                  value: kind,
                  child: Text(accountKindLabel(kind)),
                ),
            ],
            onChanged: (value) => setState(() => _kind = value ?? _kind),
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _currency,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Kode mata uang atau satuan nilai',
              helperText: 'Contoh: IDR, USD, JPY, XAU. 3 hingga 12 karakter.',
            ),
            validator: (value) =>
                RegExp(
                  r'^[A-Za-z][A-Za-z0-9]{2,11}$',
                ).hasMatch((value ?? '').trim())
                ? null
                : 'Isi kode 3 hingga 12 karakter, diawali huruf.',
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _precision,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Desimal (opsional)',
              helperText: 'Kosongkan untuk mengikuti mata uang. Maksimal 8.',
              helperMaxLines: 2,
            ),
            validator: (value) {
              if ((value ?? '').isEmpty) return null;
              final parsed = int.tryParse(value!);
              return parsed != null && parsed <= 8
                  ? null
                  : 'Pilih angka 0 hingga 8.';
            },
          ),
          if (const {
            'investment',
            'physical_asset',
            'other',
          }.contains(_kind)) ...[
            const SizedBox(height: 14),
            TextFormField(
              controller: _unit,
              decoration: const InputDecoration(
                labelText: 'Satuan jumlah (opsional)',
                helperText: 'Contoh: gram, lembar, unit.',
              ),
              validator: (value) =>
                  (value ?? '').length > 40 ? 'Maksimal 40 huruf.' : null,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: AppColors.deepClay)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Menyimpan...' : 'Simpan akun'),
          ),
        ],
      ),
    ),
  );
}

class _BalanceSheet extends StatefulWidget {
  const _BalanceSheet({
    required this.auth,
    required this.account,
    required this.current,
  });
  final AuthRepository auth;
  final LedgerAccount account;
  final Money? current;

  @override
  State<_BalanceSheet> createState() => _BalanceSheetState();
}

class _BalanceSheetState extends State<_BalanceSheet> {
  final _form = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  bool _saving = false;
  String? _error;
  final _key = 'correct-${DateTime.now().microsecondsSinceEpoch}';

  bool get _owed => const {'loan', 'credit_card'}.contains(widget.account.kind);

  int? get _target {
    final parsed = parseMoneyInput(_amount.text, widget.account.minorUnit);
    if (parsed == null) return null;
    return _owed ? -parsed : parsed;
  }

  Money _money(int atomic) => Money(
    atomic: atomic,
    currency: widget.account.currency,
    minorUnit: widget.account.minorUnit,
  );

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final reason = _reason.text.trim();
      await widget.auth.correctBalance(
        accountId: widget.account.id,
        balanceAtomic: _target!,
        description: reason.isEmpty ? null : reason,
        idempotencyKey: _key,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final target = _target;
    final delta = current == null || target == null
        ? null
        : target - current.atomic;
    final shown = current == null
        ? 'Saldo tercatat belum tersedia.'
        : _owed
        ? 'Utang tercatat: ${_money(-current.atomic).format()}'
        : 'Saldo tercatat: ${current.format()}';
    final change = delta == null
        ? null
        : delta == 0
        ? 'Sama dengan catatan, tidak ada yang berubah.'
        : 'Rumpun mencatat koreksi ${delta > 0 ? 'masuk' : 'keluar'} ${_money(delta.abs()).format()} di riwayat.';
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        22,
        22,
        22,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.account.name,
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 8),
            Text(shown, style: const TextStyle(color: AppColors.mutedInk)),
            const SizedBox(height: 18),
            TextFormField(
              controller: _amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: widget.account.minorUnit == 0
                  ? const [ThousandsFormatter()]
                  : null,
              decoration: InputDecoration(
                labelText: _owed ? 'Sisa utang sebenarnya' : 'Saldo sebenarnya',
                prefixText:
                    '${widget.account.currency == 'IDR' ? 'Rp' : widget.account.currency} ',
                helperText: widget.account.minorUnit > 0
                    ? 'Gunakan koma untuk desimal.'
                    : 'Samakan dengan aplikasi bank atau dompetmu.',
                helperMaxLines: 2,
              ),
              validator: (value) {
                if (parseMoneyInput(value ?? '', widget.account.minorUnit) ==
                    null) {
                  return 'Isi saldo yang sah.';
                }
                if (delta == 0) return 'Saldonya sudah sama.';
                return null;
              },
            ),
            if (change != null) ...[
              const SizedBox(height: 10),
              Semantics(
                liveRegion: true,
                child: Text(
                  change,
                  style: const TextStyle(color: AppColors.mutedInk),
                ),
              ),
            ],
            const SizedBox(height: 14),
            TextFormField(
              controller: _reason,
              maxLength: 240,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Alasan (opsional)',
                hintText: 'Bunga bank, biaya admin, lupa dicatat',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 4),
              Text(_error!, style: const TextStyle(color: AppColors.deepClay)),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Menyimpan...' : 'Simpan saldo'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ValuationSheet extends StatefulWidget {
  const _ValuationSheet({
    required this.auth,
    required this.account,
    required this.canWrite,
  });
  final AuthRepository auth;
  final LedgerAccount account;
  final bool canWrite;

  @override
  State<_ValuationSheet> createState() => _ValuationSheetState();
}

class _ValuationSheetState extends State<_ValuationSheet> {
  final _form = GlobalKey<FormState>();
  final _value = TextEditingController();
  final _quantity = TextEditingController();
  late Future<List<AssetValuation>> _history;
  DateTime _date = DateTime.now();
  bool _saving = false;
  String? _error;
  final _key = 'valuation-${DateTime.now().microsecondsSinceEpoch}';

  @override
  void initState() {
    super.initState();
    _history = widget.auth.valuations(widget.account.id);
  }

  @override
  void dispose() {
    _value.dispose();
    _quantity.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.recordValuation(
        accountId: widget.account.id,
        valueAtomic: parseMoneyInput(_value.text, widget.account.minorUnit)!,
        quantity: _quantity.text.trim().isEmpty
            ? null
            : _quantity.text.trim().replaceAll(',', '.'),
        effectiveAt: _date,
        idempotencyKey: _key,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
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
          widget.account.name,
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 8),
        const Text(
          'Setiap penilaian tersimpan dalam riwayat. Nilai terbaru tampil di beranda.',
          style: TextStyle(color: AppColors.mutedInk),
        ),
        if (widget.canWrite) ...[
          const SizedBox(height: 18),
          Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _value,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: widget.account.minorUnit == 0
                      ? const [ThousandsFormatter()]
                      : null,
                  decoration: InputDecoration(
                    labelText: 'Nilai saat ini',
                    prefixText: '${widget.account.currency} ',
                    helperText: widget.account.minorUnit > 0
                        ? 'Gunakan koma untuk desimal.'
                        : null,
                  ),
                  validator: (value) =>
                      parseMoneyInput(value ?? '', widget.account.minorUnit) ==
                          null
                      ? 'Isi nilai yang sah.'
                      : null,
                ),
                const SizedBox(height: 12),
                if (widget.account.unit != null)
                  TextFormField(
                    controller: _quantity,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Jumlah ${widget.account.unit}',
                    ),
                    validator: (value) =>
                        (value ?? '').isEmpty ||
                            RegExp(
                              r'^\d+(?:[,.]\d{1,18})?$',
                            ).hasMatch(value!.trim())
                        ? null
                        : 'Gunakan angka dan maksimal 18 desimal.',
                  ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    final selected = await showDatePicker(
                      context: context,
                      initialDate: _date,
                      firstDate: DateTime(1900),
                      lastDate: DateTime.now(),
                    );
                    if (selected != null) setState(() => _date = selected);
                  },
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: Text('Tanggal nilai: ${_formatDate(_date)}'),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: const TextStyle(color: AppColors.deepClay),
                  ),
                ],
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Menyimpan...' : 'Catat nilai'),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 22),
        Text('Riwayat nilai', style: Theme.of(context).textTheme.titleMedium),
        FutureBuilder<List<AssetValuation>>(
          future: _history,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Memuat riwayat nilai...'),
              );
            }
            if (snapshot.hasError) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Riwayat nilai belum dapat dimuat. ${describeAuthError(snapshot.error!)}',
                    style: const TextStyle(color: AppColors.deepClay),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _history = widget.auth.valuations(widget.account.id);
                    }),
                    child: const Text('Coba lagi'),
                  ),
                ],
              );
            }
            final values = snapshot.data ?? [];
            if (values.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('Belum ada nilai yang dicatat.'),
              );
            }
            return Column(
              children: [
                for (final value in values)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(value.value.format()),
                    subtitle: Text(
                      '${_formatDate(value.effectiveAt)}${value.quantity == null ? '' : ' · ${_trimQuantity(value.quantity!)} ${value.unit ?? ''}'}',
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );
}

class _EntrySheet extends StatefulWidget {
  const _EntrySheet({
    required this.auth,
    required this.entry,
    required this.accounts,
    required this.canWrite,
  });
  final AuthRepository auth;
  final LedgerEntry entry;
  final List<LedgerAccount> accounts;
  final bool canWrite;

  @override
  State<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<_EntrySheet> {
  final _reason = TextEditingController();
  bool _saving = false;
  String? _error;
  final _key = 'reverse-${DateTime.now().microsecondsSinceEpoch}';

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  String _name(String? id, String? fallback) {
    if (fallback != null) return fallback;
    for (final account in widget.accounts) {
      if (account.id == id) return account.name;
    }
    return 'Akun';
  }

  Future<void> _reverse() async {
    if (_saving) return;
    if (_reason.text.trim().isEmpty) {
      setState(() => _error = 'Tulis alasan pembatalan.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.reverseTransaction(
        transactionId: widget.entry.id,
        reason: _reason.text.trim(),
        idempotencyKey: _key,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    return SingleChildScrollView(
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
            entry.description,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 6),
          Text(
            '${transactionTypeLabel(entry.type)} · ${formatShortDate(entry.occurredAt)}',
            style: const TextStyle(color: AppColors.mutedInk),
          ),
          const SizedBox(height: 16),
          Text(
            entry.amount.format(
              signed: true,
              sign: entry.direction == 'out' ? -1 : 1,
            ),
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              color: FinanceColors.slate,
              fontFeatures: tabularNumbers,
            ),
          ),
          const SizedBox(height: 12),
          Text('Akun: ${_name(entry.accountId, entry.accountName)}'),
          if (entry.categoryName != null) ...[
            const SizedBox(height: 4),
            Text('Kategori: ${entry.categoryName}'),
          ],
          if (entry.destinationAmount != null) ...[
            const SizedBox(height: 8),
            Text('Diterima: ${entry.destinationAmount!.format()}'),
            Text(
              'Ke: ${_name(entry.destinationAccountId, entry.destinationAccountName)}',
            ),
          ],
          if (entry.reversesTransactionId != null) ...[
            const SizedBox(height: 14),
            const Text('Ini catatan pembatalan. Catatan asal tetap tersimpan.'),
          ],
          if (widget.canWrite && entry.reversesTransactionId == null) ...[
            const SizedBox(height: 22),
            const Divider(color: AppColors.hairline),
            const SizedBox(height: 14),
            const Text(
              'Salah catat? Pembatalan membuat catatan balik tanpa menghapus yang asli.',
              style: TextStyle(color: AppColors.mutedInk, fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Alasan pembatalan'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: const TextStyle(color: AppColors.deepClay)),
            ],
            const SizedBox(height: 12),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.deepClay,
              ),
              onPressed: _saving ? null : _reverse,
              child: Text(_saving ? 'Membatalkan...' : 'Batalkan transaksi'),
            ),
          ],
        ],
      ),
    );
  }
}
