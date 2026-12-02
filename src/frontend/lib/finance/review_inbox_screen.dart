import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart';
import '../tunas/tunas.dart';
import 'finance_tokens.dart';

class _ReviewPayload {
  const _ReviewPayload(this.candidates, this.accounts, this.categories);
  final List<Candidate> candidates;
  final List<LedgerAccount> accounts;
  final List<SpendingCategory> categories;
}

class _CandidateGroup {
  const _CandidateGroup({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.items,
    this.account,
  });

  final String key;
  final String title;
  final String subtitle;
  final IconData icon;
  final List<Candidate> items;
  final LedgerAccount? account;
}

class ReviewInboxScreen extends StatefulWidget {
  const ReviewInboxScreen({super.key, required this.auth});

  final AuthRepository auth;

  @override
  State<ReviewInboxScreen> createState() => _ReviewInboxScreenState();
}

class _ReviewInboxScreenState extends State<ReviewInboxScreen> {
  late Future<_ReviewPayload> _future;
  final Set<String> _selectedIds = {};
  final Set<String> _collapsedGroups = {};
  bool _selectionMode = false;
  bool _bulkBusy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_ReviewPayload> _load() async {
    final res = await Future.wait<Object>([
      widget.auth.candidates(),
      widget.auth.accounts(),
      widget.auth.categories(),
    ]);
    return _ReviewPayload(
      (res[0] as CandidateList).items,
      res[1] as List<LedgerAccount>,
      res[2] as List<SpendingCategory>,
    );
  }

  Future<void> _reload({String? banner}) async {
    final next = _load();
    setState(() {
      _future = next;
      _selectedIds.clear();
      _selectionMode = false;
      _bulkBusy = false;
      if (banner != null) _statusMessage = banner;
    });
    await next.then<void>((_) {}).catchError((Object _) {});
  }

  List<_CandidateGroup> _groupCandidates(
    List<Candidate> items,
    List<LedgerAccount> accounts,
  ) {
    final byId = {for (final a in accounts) a.id: a};
    final grouped = <String, List<Candidate>>{};
    final groupMeta = <String, (String, String, IconData, LedgerAccount?)>{};

    for (final c in items) {
      final matchedId = suggestedAccountId(c, accounts);
      final account = matchedId == null ? null : byId[matchedId];
      if (account != null) {
        final key = 'acc:${account.id}';
        grouped.putIfAbsent(key, () => []).add(c);
        groupMeta[key] = (
          account.name,
          accountKindLabel(account.kind),
          accountKindIcon(account.kind),
          account,
        );
      } else {
        final issuer = c.issuer?.trim();
        final key = issuer != null && issuer.isNotEmpty
            ? 'issuer:${issuer.toLowerCase()}'
            : 'unassigned';
        grouped.putIfAbsent(key, () => []).add(c);
        groupMeta[key] = (
          issuer != null && issuer.isNotEmpty
              ? 'Perlu pilih akun ($issuer)'
              : 'Perlu pilih akun',
          'Email belum terhubung ke akun',
          Icons.help_outline,
          null,
        );
      }
    }

    final result = <_CandidateGroup>[];
    for (final entry in grouped.entries) {
      final (title, subtitle, icon, account) = groupMeta[entry.key]!;
      result.add(
        _CandidateGroup(
          key: entry.key,
          title: title,
          subtitle: subtitle,
          icon: icon,
          items: entry.value,
          account: account,
        ),
      );
    }
    // Matched accounts first (by item count desc), unassigned groups at bottom.
    result.sort((a, b) {
      if (a.account != null && b.account == null) return -1;
      if (a.account == null && b.account != null) return 1;
      return b.items.length.compareTo(a.items.length);
    });
    return result;
  }

  bool _isReadyForBulk(Candidate c, List<LedgerAccount> accounts) {
    if (c.needsInput) return false;
    final accId = suggestedAccountId(c, accounts);
    if (accId == null) return false;
    if (c.transactionType == 'transfer' && c.destinationAccountId == null) {
      return false;
    }
    return true;
  }

  List<Map<String, dynamic>> _buildConfirmItems(
    List<Candidate> items,
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories, {
    String? overrideAccountId,
    String? overrideCategoryId,
  }) {
    final defaultExpense = categories
        .where((c) => c.type == 'expense' && c.name == 'General expense')
        .firstOrNull;
    final defaultIncome = categories
        .where((c) => c.type == 'income' && c.name == 'General income')
        .firstOrNull;
    return [
      for (final c in items)
        {
          'candidate_id': c.id,
          'version': c.version,
          'account_id': overrideAccountId ?? suggestedAccountId(c, accounts),
          if (c.suggestedDebtId != null)
            'debt_id': c.suggestedDebtId
          else if (c.transactionType != 'transfer')
            'category_id':
                overrideCategoryId ??
                c.categoryId ??
                (c.transactionType == 'income'
                    ? defaultIncome?.id
                    : defaultExpense?.id),
          if (c.transactionType == 'transfer' && c.destinationAccountId != null)
            'destination_account_id': c.destinationAccountId,
        },
    ];
  }

  Future<void> _bulkConfirm(
    List<Candidate> targets,
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories,
  ) async {
    if (_bulkBusy || targets.isEmpty) return;

    // If any target lacks an account, ask once for an account to apply to them.
    String? fallbackAccountId;
    final missingAccount = targets.any(
      (c) => suggestedAccountId(c, accounts) == null,
    );
    if (missingAccount) {
      final spendable = accounts
          .where(
            (a) => !const {
              'investment',
              'physical_asset',
              'other',
            }.contains(a.kind),
          )
          .toList();
      final picked = await showAccountPickerSheet(
        context,
        accounts: spendable,
        title: 'Pilih akun untuk ${targets.length} usulan',
      );
      if (picked == null || !mounted) return;
      fallbackAccountId = picked.id;
    }

    setState(() => _bulkBusy = true);
    try {
      final payload = _buildConfirmItems(
        targets,
        accounts,
        categories,
        overrideAccountId: fallbackAccountId,
      );
      final res = await widget.auth.bulkConfirmCandidates(payload);
      if (!mounted) return;
      final note = res.failed.isEmpty
          ? '${res.succeededCount} transaksi berhasil dicatat.'
          : '${res.succeededCount} dicatat, ${res.failed.length} perlu dilengkapi dulu.';
      await _reload(banner: note);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bulkBusy = false;
        _statusMessage = describeAuthError(e);
      });
    }
  }

  Future<void> _bulkAction(String action, List<Candidate> targets) async {
    if (_bulkBusy || targets.isEmpty) return;
    setState(() => _bulkBusy = true);
    try {
      final res = await widget.auth.bulkActionCandidates(action, [
        for (final c in targets) {'candidate_id': c.id, 'version': c.version},
      ]);
      if (!mounted) return;
      final verb = action == 'duplicate' ? 'ditandai duplikat' : 'ditolak';
      await _reload(banner: '${res.succeededCount} usulan $verb.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bulkBusy = false;
        _statusMessage = describeAuthError(e);
      });
    }
  }

  Future<void> _openBulkEdit(
    List<Candidate> targets,
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories,
  ) async {
    if (_bulkBusy || targets.isEmpty) return;
    final spendable = accounts
        .where(
          (a) =>
              !const {'investment', 'physical_asset', 'other'}.contains(a.kind),
        )
        .toList();
    String? accountId;
    String? categoryId;
    final allExpense = targets.every((c) => c.transactionType != 'income');
    final catType = allExpense ? 'expense' : 'income';
    final catChoices = categories.where((c) => c.type == catType).toList();

    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (context, update) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Atur ${targets.length} usulan sekaligus',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 6),
              const Text(
                'Pilih akun atau kategori yang ingin diterapkan ke semua usulan terpilih.',
                style: TextStyle(color: AppColors.mutedInk),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: accountId,
                decoration: const InputDecoration(labelText: 'Akun (opsional)'),
                items: [
                  for (final a in spendable)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: (v) => update(() => accountId = v),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: categoryId,
                decoration: const InputDecoration(
                  labelText: 'Kategori (opsional)',
                ),
                items: [
                  for (final c in catChoices)
                    DropdownMenuItem(value: c.id, child: Text(c.name)),
                ],
                onChanged: (v) => update(() => categoryId = v),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: accountId == null && categoryId == null
                    ? null
                    : () => Navigator.pop(sheetCtx, true),
                child: const Text('Terapkan ke pilihan'),
              ),
            ],
          ),
        ),
      ),
    );
    if (applied != true || !mounted) return;
    setState(() => _bulkBusy = true);
    try {
      final res = await widget.auth.bulkEditCandidates(
        [
          for (final c in targets) {'candidate_id': c.id, 'version': c.version},
        ],
        accountId: accountId,
        categoryId: categoryId,
      );
      if (!mounted) return;
      await _reload(banner: '${res.succeededCount} usulan diperbarui.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bulkBusy = false;
        _statusMessage = describeAuthError(e);
      });
    }
  }

  Future<void> _openRulesSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CandidateRulesSheet(auth: widget.auth),
    );
    if (mounted) await _reload();
  }

  Future<void> _openQuickSheet(
    Candidate c,
    List<LedgerAccount> accounts,
    List<SpendingCategory> categories,
  ) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => CandidateQuickSheet(
        auth: widget.auth,
        candidate: c,
        accounts: accounts,
        categories: categories,
      ),
    );
    if (result != null && mounted) {
      await _reload(banner: result);
    }
  }

  void _toggleSelect(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectedIds.add(id);
        _selectionMode = true;
      }
    });
  }

  void _toggleGroupSelection(_CandidateGroup group) {
    final ids = group.items.map((c) => c.id).toSet();
    final allSelected = ids.every(_selectedIds.contains);
    setState(() {
      if (allSelected) {
        _selectedIds.removeAll(ids);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectedIds.addAll(ids);
        _selectionMode = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_ReviewPayload>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const DataStateView(
            icon: Icons.mark_email_read_outlined,
            title: 'Memeriksa usulan transaksi',
            message: 'Rumpun sedang mengelompokkan usulan dari emailmu.',
            loading: true,
          );
        }
        if (snapshot.hasError) {
          return DataStateView(
            icon: Icons.sync_problem_outlined,
            title: 'Usulan belum dapat dibuka',
            message: describeAuthError(snapshot.error!),
            actionLabel: 'Coba lagi',
            onAction: _reload,
          );
        }

        final data = snapshot.data!;
        final items = data.candidates;
        final accounts = data.accounts;
        final categories = data.categories;
        final catById = {for (final c in categories) c.id: c.name};

        if (items.isEmpty) {
          return DataStateView(
            icon: Icons.done_all,
            mood: TunasMood.wave,
            title: 'Semua sudah beres',
            message:
                'Tidak ada usulan transaksi yang menunggu. Email baru dari bank akan muncul di sini.',
            actionLabel: 'Muat ulang',
            onAction: _reload,
          );
        }

        final groups = _groupCandidates(items, accounts);
        final readyItems = items
            .where((c) => _isReadyForBulk(c, accounts))
            .toList();
        final selectedCandidates = items
            .where((c) => _selectedIds.contains(c.id))
            .toList();

        return Column(
          children: [
            // Compact header bar with selection toggle & quick bulk-ready CTA
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _selectionMode
                              ? '${_selectedIds.length} dipilih'
                              : '${items.length} usulan menunggu',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                        Text(
                          _selectionMode
                              ? 'Ketuk kartu untuk memilih atau melepas.'
                              : 'Dikelompokkan per akun. Ketuk kartu untuk ubah dan catat.',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_selectionMode)
                    TextButton(
                      onPressed: () => setState(() {
                        _selectedIds.clear();
                        _selectionMode = false;
                      }),
                      child: const Text('Batal'),
                    )
                  else ...[
                    IconButton(
                      tooltip: 'Aturan otomatis',
                      onPressed: _openRulesSheet,
                      icon: const Icon(
                        Icons.auto_awesome_outlined,
                        color: AppColors.forest,
                      ),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(() => _selectionMode = true),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: const Text('Pilih'),
                    ),
                  ],
                ],
              ),
            ),
            if (!_selectionMode && readyItems.length >= 2)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    backgroundColor: AppColors.forest,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _bulkBusy
                      ? null
                      : () => _bulkConfirm(readyItems, accounts, categories),
                  icon: const Icon(Icons.done_all, size: 20),
                  label: Text('Terima semua yang siap (${readyItems.length})'),
                ),
              ),
            if (_statusMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: FinanceColors.sage,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _statusMessage!,
                          style: const TextStyle(
                            color: AppColors.forest,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Tutup pesan',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => setState(() => _statusMessage = null),
                        icon: const Icon(
                          Icons.close,
                          size: 18,
                          color: AppColors.forest,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                color: AppColors.forest,
                onRefresh: () => _reload(),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    4,
                    20,
                    _selectionMode ? 110 : 32,
                  ),
                  children: [
                    for (final group in groups) ...[
                      _GroupSection(
                        group: group,
                        collapsed: _collapsedGroups.contains(group.key),
                        selectionMode: _selectionMode,
                        selectedIds: _selectedIds,
                        readyCount: group.items
                            .where((c) => _isReadyForBulk(c, accounts))
                            .length,
                        busy: _bulkBusy,
                        catById: catById,
                        onToggleCollapse: () => setState(() {
                          if (_collapsedGroups.contains(group.key)) {
                            _collapsedGroups.remove(group.key);
                          } else {
                            _collapsedGroups.add(group.key);
                          }
                        }),
                        onSelectAllInGroup: () => _toggleGroupSelection(group),
                        onAcceptGroup: () {
                          final ready = group.items
                              .where((c) => _isReadyForBulk(c, accounts))
                              .toList();
                          _bulkConfirm(ready, accounts, categories);
                        },
                        onTapCandidate: (c) {
                          if (_selectionMode) {
                            _toggleSelect(c.id);
                          } else {
                            _openQuickSheet(c, accounts, categories);
                          }
                        },
                        onLongPressCandidate: (c) => _toggleSelect(c.id),
                        onQuickConfirm: (c) =>
                            _bulkConfirm([c], accounts, categories),
                        onQuickReject: (c) => _bulkAction('reject', [c]),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
              ),
            ),
            if (_selectionMode && selectedCandidates.isNotEmpty)
              Container(
                decoration: const BoxDecoration(
                  color: AppColors.surface,
                  border: Border(top: BorderSide(color: AppColors.hairline)),
                ),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                child: SafeArea(
                  top: false,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.forest,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(48, 46),
                        ),
                        onPressed: _bulkBusy
                            ? null
                            : () => _bulkConfirm(
                                selectedCandidates,
                                accounts,
                                categories,
                              ),
                        icon: const Icon(Icons.check, size: 18),
                        label: Text('Terima (${selectedCandidates.length})'),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 46),
                        ),
                        onPressed: _bulkBusy
                            ? null
                            : () => _openBulkEdit(
                                selectedCandidates,
                                accounts,
                                categories,
                              ),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Atur'),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 46),
                          foregroundColor: AppColors.deepClay,
                        ),
                        onPressed: _bulkBusy
                            ? null
                            : () => _bulkAction('reject', selectedCandidates),
                        child: const Text('Tolak'),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 46),
                          foregroundColor: AppColors.mutedInk,
                        ),
                        onPressed: _bulkBusy
                            ? null
                            : () =>
                                  _bulkAction('duplicate', selectedCandidates),
                        child: const Text('Duplikat'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GroupSection extends StatelessWidget {
  const _GroupSection({
    required this.group,
    required this.collapsed,
    required this.selectionMode,
    required this.selectedIds,
    required this.readyCount,
    required this.busy,
    required this.catById,
    required this.onToggleCollapse,
    required this.onSelectAllInGroup,
    required this.onAcceptGroup,
    required this.onTapCandidate,
    required this.onLongPressCandidate,
    required this.onQuickConfirm,
    required this.onQuickReject,
  });

  final _CandidateGroup group;
  final bool collapsed;
  final bool selectionMode;
  final Set<String> selectedIds;
  final int readyCount;
  final bool busy;
  final Map<String, String> catById;
  final VoidCallback onToggleCollapse;
  final VoidCallback onSelectAllInGroup;
  final VoidCallback onAcceptGroup;
  final ValueChanged<Candidate> onTapCandidate;
  final ValueChanged<Candidate> onLongPressCandidate;
  final ValueChanged<Candidate> onQuickConfirm;
  final ValueChanged<Candidate> onQuickReject;

  @override
  Widget build(BuildContext context) {
    final allSelected = group.items.every((c) => selectedIds.contains(c.id));
    final currency = group.items.first.amount?.currency ?? 'IDR';
    final totalAtomic = group.items.fold<int>(
      0,
      (sum, c) => sum + (c.amount?.atomic ?? 0),
    );
    final subtotal = Money(atomic: totalAtomic, currency: currency);

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(18),
              bottom: Radius.circular(collapsed ? 18 : 0),
            ),
            onTap: onToggleCollapse,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
              child: Row(
                children: [
                  if (selectionMode)
                    Checkbox(
                      value: allSelected,
                      activeColor: AppColors.forest,
                      onChanged: (_) => onSelectAllInGroup(),
                    )
                  else
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: group.account != null
                            ? FinanceColors.sage
                            : FinanceColors.apricot,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        group.icon,
                        size: 20,
                        color: group.account != null
                            ? AppColors.forest
                            : AppColors.deepClay,
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.title,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: AppColors.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${group.items.length} item · ${subtotal.format()}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!selectionMode && readyCount > 0 && group.account != null)
                    TextButton(
                      onPressed: busy ? null : onAcceptGroup,
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.forest,
                        backgroundColor: FinanceColors.sage,
                        minimumSize: const Size(48, 38),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: Text(
                        'Terima ($readyCount)',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  const SizedBox(width: 4),
                  Icon(
                    collapsed ? Icons.expand_more : Icons.expand_less,
                    color: AppColors.mutedInk,
                  ),
                ],
              ),
            ),
          ),
          if (!collapsed) ...[
            const Divider(height: 1, color: AppColors.hairline),
            for (var i = 0; i < group.items.length; i++) ...[
              if (i > 0)
                const Divider(
                  height: 1,
                  indent: 14,
                  endIndent: 14,
                  color: AppColors.hairline,
                ),
              _CandidateCompactRow(
                candidate: group.items[i],
                categoryName: group.items[i].categoryId == null
                    ? null
                    : catById[group.items[i].categoryId],
                hasAccount: group.account != null,
                selectionMode: selectionMode,
                selected: selectedIds.contains(group.items[i].id),
                busy: busy,
                onTap: () => onTapCandidate(group.items[i]),
                onLongPress: () => onLongPressCandidate(group.items[i]),
                onQuickConfirm: () => onQuickConfirm(group.items[i]),
                onQuickReject: () => onQuickReject(group.items[i]),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _CandidateCompactRow extends StatelessWidget {
  const _CandidateCompactRow({
    required this.candidate,
    required this.categoryName,
    required this.hasAccount,
    required this.selectionMode,
    required this.selected,
    required this.busy,
    required this.onTap,
    required this.onLongPress,
    required this.onQuickConfirm,
    required this.onQuickReject,
  });

  final Candidate candidate;
  final String? categoryName;
  final bool hasAccount;
  final bool selectionMode;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onQuickConfirm;
  final VoidCallback onQuickReject;

  @override
  Widget build(BuildContext context) {
    final c = candidate;
    final canOneTap =
        hasAccount &&
        !c.needsInput &&
        (c.transactionType != 'transfer' ||
            c.destinationAccountId != null ||
            c.suggestedDebtId != null);
    final title = c.recipientName ?? c.description ?? 'Tanpa keterangan';
    final subtitleParts = <String>[
      if (c.occurredAt != null) formatShortDate(c.occurredAt!),
      ?categoryName,
      if (c.suggestedDebtId != null) 'Cicilan utang',
      if (c.learnedRule) 'Otomatis',
      if (c.transactionType == 'income') 'Pemasukan',
      if (c.transactionType == 'transfer') 'Pindah dana',
      if (c.needsInput) 'Perlu dilengkapi',
    ];

    return InkWell(
      onTap: busy ? null : onTap,
      onLongPress: busy ? null : onLongPress,
      child: Container(
        color: selected ? FinanceColors.sage.withValues(alpha: 0.65) : null,
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (selectionMode) ...[
              Checkbox(
                value: selected,
                activeColor: AppColors.forest,
                onChanged: (_) => onTap(),
              ),
              const SizedBox(width: 4),
            ],
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14.5,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitleParts.join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: c.needsInput
                          ? AppColors.deepClay
                          : AppColors.mutedInk,
                      fontWeight: c.needsInput
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    c.amount?.format() ?? 'Jumlah belum terbaca',
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                      color: c.amount == null
                          ? AppColors.deepClay
                          : c.transactionType == 'income'
                          ? AppColors.forest
                          : FinanceColors.slate,
                      fontFeatures: tabularNumbers,
                    ),
                  ),
                  if (!selectionMode) ...[
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (canOneTap)
                          IconButton(
                            tooltip: 'Catat sekarang',
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 40,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: busy ? null : onQuickConfirm,
                            icon: const Icon(
                              Icons.check_circle_outline,
                              size: 22,
                              color: AppColors.forest,
                            ),
                          ),
                        IconButton(
                          tooltip: 'Tolak usulan',
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 40,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: busy ? null : onQuickReject,
                          icon: const Icon(
                            Icons.close,
                            size: 20,
                            color: AppColors.mutedInk,
                          ),
                        ),
                      ],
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

/// Unified single bottom sheet to inspect, edit any field, and confirm (or
/// reject / mark duplicate) a candidate without navigating across 3 screens.
class CandidateQuickSheet extends StatefulWidget {
  const CandidateQuickSheet({
    super.key,
    required this.auth,
    required this.candidate,
    required this.accounts,
    required this.categories,
  });

  final AuthRepository auth;
  final Candidate candidate;
  final List<LedgerAccount> accounts;
  final List<SpendingCategory> categories;

  @override
  State<CandidateQuickSheet> createState() => _CandidateQuickSheetState();
}

class _CandidateQuickSheetState extends State<CandidateQuickSheet> {
  late final TextEditingController _description;
  late final TextEditingController _amount;
  late String _type;
  late DateTime _occurredAt;
  String? _accountId;
  String? _destinationAccountId;
  String? _categoryId;
  List<DebtItem> _activeDebts = const [];
  bool _linkDebt = false;
  String? _debtId;
  bool _saving = false;
  String? _error;

  String get _currency => widget.candidate.amount?.currency ?? 'IDR';
  int get _minorUnit => defaultMinorUnit(_currency);

  List<LedgerAccount> get _spendableAccounts => widget.accounts
      .where(
        (a) =>
            a.currency == _currency &&
            !const {'investment', 'physical_asset', 'other'}.contains(a.kind),
      )
      .toList();

  @override
  void initState() {
    super.initState();
    final c = widget.candidate;
    _description = TextEditingController(
      text: c.description ?? c.recipientName ?? '',
    );
    final rawAmount = c.amount == null
        ? ''
        : c.amount!.format().replaceFirst(RegExp(r'^\S+\s+'), '');
    _amount = TextEditingController(text: rawAmount);
    _type = c.transactionType ?? 'expense';
    _occurredAt = c.occurredAt ?? DateTime.now();
    _accountId = suggestedAccountId(c, _spendableAccounts);
    _destinationAccountId = c.destinationAccountId;
    final matchingCats = widget.categories
        .where((cat) => cat.type == _type)
        .toList();
    _categoryId =
        (c.categoryId != null &&
                matchingCats.any((cat) => cat.id == c.categoryId)
            ? c.categoryId
            : null) ??
        matchingCats
            .where(
              (cat) =>
                  cat.name ==
                  (_type == 'income' ? 'General income' : 'General expense'),
            )
            .firstOrNull
            ?.id ??
        matchingCats.firstOrNull?.id;
    _debtId = c.suggestedDebtId;
    _linkDebt = c.suggestedDebtId != null;
    _loadActiveDebts();
  }

  Future<void> _loadActiveDebts() async {
    try {
      final list = await widget.auth.debts(status: 'active');
      if (!mounted) return;
      final matching = list.activeItems
          .where((d) => d.principal.currency == _currency)
          .toList();
      setState(() {
        _activeDebts = matching;
        _dropMismatchedDebt();
      });
    } catch (_) {
      // Optional enrichment; candidate can still be confirmed normally.
    }
  }

  /// Money leaving an account repays what we owe; money arriving settles
  /// what is owed to us. The backend enforces the same pairing.
  List<DebtItem> get _debtsForType =>
      _activeDebts.where((d) => d.isPayable == (_type != 'income')).toList();

  DebtItem? get _selectedDebt => _linkDebt
      ? _debtsForType.where((d) => d.id == _debtId).firstOrNull
      : null;

  void _dropMismatchedDebt() {
    if (_debtId != null && !_debtsForType.any((d) => d.id == _debtId)) {
      _debtId = null;
      _linkDebt = false;
    }
  }

  @override
  void dispose() {
    _description.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _occurredAt,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (date == null || !mounted) return;
    setState(() {
      _occurredAt = DateTime(
        date.year,
        date.month,
        date.day,
        _occurredAt.hour,
        _occurredAt.minute,
      );
    });
  }

  Future<void> _confirmNow() async {
    if (_saving) return;
    final parsed = parseMoneyInput(_amount.text, _minorUnit);
    final desc = _description.text.trim();
    if (parsed == null || parsed <= 0) {
      setState(() => _error = 'Isi jumlah transaksi yang sah.');
      return;
    }
    if (desc.isEmpty) {
      setState(() => _error = 'Tulis keterangan transaksi.');
      return;
    }
    if (_accountId == null) {
      setState(() => _error = 'Pilih akun terlebih dahulu.');
      return;
    }
    if (_type == 'transfer' &&
        !_linkDebt &&
        (_destinationAccountId == null ||
            _destinationAccountId == _accountId)) {
      setState(() => _error = 'Pilih akun tujuan yang berbeda.');
      return;
    }
    if (_type != 'transfer' && !_linkDebt && _categoryId == null) {
      setState(() => _error = 'Pilih kategori terlebih dahulu.');
      return;
    }
    if (_linkDebt && _debtId == null) {
      setState(() => _error = 'Pilih utang atau piutang tujuan.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.confirmCandidate(
        widget.candidate.id,
        widget.candidate.version,
        accountId: _accountId!,
        categoryId: (_type == 'transfer' || _linkDebt) ? null : _categoryId,
        destinationAccountId: _type == 'transfer' && !_linkDebt
            ? _destinationAccountId
            : null,
        description: desc,
        amountAtomic: parsed,
        occurredAt: _occurredAt,
        transactionType: _type,
        debtId: _linkDebt ? _debtId : null,
      );
      if (mounted) {
        Navigator.pop(
          context,
          _linkDebt
              ? (_type == 'income'
                    ? 'Pelunasan piutang dicatat.'
                    : 'Pembayaran utang dicatat.')
              : 'Transaksi dicatat.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(e);
        });
      }
    }
  }

  Future<void> _saveDraft() async {
    if (_saving) return;
    final parsed = parseMoneyInput(_amount.text, _minorUnit);
    final desc = _description.text.trim();
    if (parsed == null || parsed <= 0 || desc.isEmpty) {
      setState(() => _error = 'Isi jumlah dan keterangan dulu.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.auth.editCandidate(widget.candidate.id, {
        'version': widget.candidate.version,
        'amount_atomic': parsed,
        'currency': _currency,
        'description': desc,
        'occurred_at': _occurredAt.toUtc().toIso8601String(),
        'account_id': _accountId,
        'transaction_type': _type,
        'category_id': _type == 'transfer' ? null : _categoryId,
        'destination_account_id': _type == 'transfer'
            ? _destinationAccountId
            : null,
      });
      if (mounted) Navigator.pop(context, 'Perubahan usulan disimpan.');
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAuthError(e);
        });
      }
    }
  }

  Future<void> _discard(String action) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (action == 'duplicate') {
        await widget.auth.markDuplicateCandidate(
          widget.candidate.id,
          widget.candidate.version,
        );
      } else {
        await widget.auth.rejectCandidate(
          widget.candidate.id,
          widget.candidate.version,
        );
      }
      if (mounted) {
        Navigator.pop(
          context,
          action == 'duplicate' ? 'Ditandai duplikat.' : 'Usulan ditolak.',
        );
      }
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
    final c = widget.candidate;
    final accounts = _spendableAccounts;
    final categories = widget.categories
        .where((cat) => cat.type == _type)
        .toList();
    if (_categoryId == null ||
        !categories.any((cat) => cat.id == _categoryId)) {
      _categoryId = categories.firstOrNull?.id;
    }
    final selectedAccount = accounts
        .where((a) => a.id == _accountId)
        .firstOrNull;
    final selectedDest = accounts
        .where((a) => a.id == _destinationAccountId)
        .firstOrNull;
    final debtsForType = _debtsForType;
    final selectedDebt = _selectedDebt;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Periksa & catat',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      if (c.issuer != null ||
                          c.recipientName != null ||
                          c.recipientAccount != null)
                        Text(
                          [
                            if (c.issuer != null) 'Email ${c.issuer}',
                            ?c.recipientName,
                            ?c.recipientAccount,
                          ].join(' · '),
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Tutup',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 14),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'expense', label: Text('Keluar')),
                ButtonSegment(value: 'income', label: Text('Masuk')),
                ButtonSegment(value: 'transfer', label: Text('Pindah')),
              ],
              selected: {_type},
              onSelectionChanged: (v) => setState(() {
                _type = v.first;
                _categoryId = null;
                _dropMismatchedDebt();
              }),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: _minorUnit == 0
                  ? const [ThousandsFormatter()]
                  : null,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: FinanceColors.slate,
                fontFeatures: tabularNumbers,
              ),
              decoration: InputDecoration(
                labelText: 'Jumlah ($_currency)',
                prefixText: '${_currency == 'IDR' ? 'Rp' : _currency} ',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _description,
              maxLength: 240,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Keterangan',
                counterText: '',
              ),
            ),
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
                  selectedAccount?.name ?? 'Pilih akun',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: selectedAccount == null
                        ? AppColors.deepClay
                        : AppColors.ink,
                  ),
                ),
                subtitle: Text(
                  jevSuggestionNote(c, 'account_id', _accountId) ??
                      (_type == 'income' ? 'Masuk ke akun' : 'Dari akun'),
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _saving
                    ? null
                    : () async {
                        final picked = await showAccountPickerSheet(
                          context,
                          accounts: accounts,
                          selectedId: _accountId,
                          title: _type == 'income'
                              ? 'Pilih akun penerima'
                              : 'Pilih akun sumber',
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
            const SizedBox(height: 12),
            if (_type == 'transfer')
              Material(
                color: AppColors.paper,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: AppColors.hairline),
                ),
                child: ListTile(
                  leading: Icon(
                    selectedDebt != null
                        ? Icons.handshake_outlined
                        : Icons.arrow_forward,
                    color: AppColors.forest,
                  ),
                  title: Text(
                    selectedDebt?.name ??
                        selectedDest?.name ??
                        (debtsForType.isEmpty
                            ? 'Pilih akun tujuan'
                            : 'Pilih akun atau utang'),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: selectedDebt == null && selectedDest == null
                          ? AppColors.deepClay
                          : AppColors.ink,
                    ),
                  ),
                  subtitle: Text(
                    selectedDebt != null
                        ? 'Bayar utang ke ${selectedDebt.counterparty} · Sisa ${selectedDebt.remaining.format()}'
                        : jevSuggestionNote(
                                c,
                                'destination_account_id',
                                _destinationAccountId,
                              ) ??
                              'Ke akun',
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _saving
                      ? null
                      : () async {
                          final picked = await showTransferTargetSheet(
                            context,
                            accounts: accounts
                                .where((a) => a.id != _accountId)
                                .toList(),
                            debts: debtsForType,
                            selectedAccountId: selectedDebt == null
                                ? _destinationAccountId
                                : null,
                            selectedDebtId: selectedDebt?.id,
                          );
                          if (picked != null && mounted) {
                            setState(() {
                              _error = null;
                              if (picked.debt != null) {
                                _linkDebt = true;
                                _debtId = picked.debt!.id;
                              } else {
                                _linkDebt = false;
                                _debtId = null;
                                _destinationAccountId = picked.account!.id;
                              }
                            });
                          }
                        },
                ),
              )
            else ...[
              if (debtsForType.isNotEmpty) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    _type == 'income'
                        ? 'Catat sebagai pelunasan piutang'
                        : 'Catat sebagai bayar utang',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    _type == 'income'
                        ? 'Sisa piutang langsung berkurang, tanpa catatan ganda.'
                        : 'Sisa utang langsung berkurang, tanpa catatan ganda.',
                    style: const TextStyle(fontSize: 12),
                  ),
                  value: _linkDebt,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() {
                          _linkDebt = v;
                          if (v && _debtId == null) {
                            _debtId = debtsForType.first.id;
                          }
                        }),
                ),
                if (_linkDebt) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final d in debtsForType)
                        ChoiceChip(
                          label: Text('${d.name} (${d.counterparty})'),
                          selected: _debtId == d.id,
                          onSelected: _saving
                              ? null
                              : (_) => setState(() => _debtId = d.id),
                        ),
                    ],
                  ),
                ],
              ],
              if (!_linkDebt)
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _categoryId,
                  decoration: const InputDecoration(labelText: 'Kategori'),
                  items: [
                    for (final cat in categories)
                      DropdownMenuItem(value: cat.id, child: Text(cat.name)),
                  ],
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _categoryId = v),
                ),
            ],
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _saving ? null : _pickDate,
              icon: const Icon(Icons.calendar_today_outlined, size: 18),
              label: Text('Tanggal: ${formatShortDate(_occurredAt)}'),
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
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: _saving ? null : _confirmNow,
              child: Text(
                _saving ? 'Memproses...' : 'Catat sekarang',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _saving ? null : _saveDraft,
                    child: const Text('Simpan draf'),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _saving ? null : () => _discard('duplicate'),
                  child: const Text('Duplikat'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.deepClay,
                  ),
                  onPressed: _saving ? null : () => _discard('reject'),
                  child: const Text('Tolak'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CandidateRulesSheet extends StatefulWidget {
  const _CandidateRulesSheet({required this.auth});

  final AuthRepository auth;

  @override
  State<_CandidateRulesSheet> createState() => _CandidateRulesSheetState();
}

class _CandidateRulesSheetState extends State<_CandidateRulesSheet> {
  late Future<List<CandidateRuleItem>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.auth.candidateRules();
  }

  Future<void> _reload() async {
    final next = widget.auth.candidateRules();
    setState(() {
      _future = next;
    });
    await next;
  }

  Future<void> _delete(CandidateRuleItem rule) async {
    try {
      await widget.auth.deleteCandidateRule(rule.id);
      if (mounted) await _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(describeAuthError(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      builder: (context, controller) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Aturan otomatis Tinjau',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Dipelajari otomatis setiap kali kamu menerima usulan.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.mutedInk,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Tutup',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: FutureBuilder<List<CandidateRuleItem>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        describeAuthError(snapshot.error!),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                final rules = snapshot.data ?? const [];
                if (rules.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Belum ada aturan. Begitu kamu menerima transaksi dari Tinjau, Rumpun otomatis mengingat akun dan kategorinya.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.mutedInk),
                      ),
                    ),
                  );
                }
                return ListView.separated(
                  controller: controller,
                  padding: const EdgeInsets.all(16),
                  itemCount: rules.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final r = rules[index];
                    final targets = <String>[
                      if (r.accountName != null) r.accountName!,
                      if (r.debtName != null) 'Utang: ${r.debtName}',
                      if (r.categoryName != null) r.categoryName!,
                    ].join(' · ');
                    return Material(
                      color: AppColors.paper,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: AppColors.hairline),
                      ),
                      child: ListTile(
                        title: Text(
                          r.displayLabel,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${targets.isEmpty ? r.matchField : targets} (${r.hitCount}x)',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        trailing: IconButton(
                          tooltip: 'Hapus aturan',
                          onPressed: () => _delete(r),
                          icon: const Icon(
                            Icons.delete_outline,
                            color: AppColors.deepClay,
                            size: 20,
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
