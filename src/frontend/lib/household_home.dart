import 'package:flutter/material.dart';

import 'api/auth_repository.dart';
import 'api/models.dart';
import 'finance/bills_screen.dart';
import 'finance/debts_screen.dart';
import 'finance/finance_tokens.dart';
import 'finance/finance_navigation.dart';
import 'finance/quick_record_sheet.dart';
import 'ledger_screen.dart';
import 'lists/lists_repository.dart';
import 'tunas/tunas.dart';
import 'main.dart';

const _sage = Color(0xFFEDF2ED);
const _apricot = Color(0xFFFFE9DB);
const _slate = Color(0xFF354C60);

class HouseholdHome extends StatefulWidget {
  const HouseholdHome({
    super.key,
    required this.auth,
    required this.onFinance,
    required this.onProfile,
    required this.onRecord,
    this.onLists,
    this.active = true,
  });
  final AuthRepository auth;
  final ValueChanged<String?>? onLists;
  final bool active;
  final ValueChanged<int> onFinance;
  final VoidCallback onProfile;
  final Future<bool> Function() onRecord;

  @override
  State<HouseholdHome> createState() => _HouseholdHomeState();
}

class _HouseholdHomeState extends State<HouseholdHome> {
  late Future<Dashboard> _dashboard;
  late Future<CandidateList> _reviews;
  late Future<MonthlyCashflow> _cashflow;
  late Future<RecurringBillList> _bills;
  late Future<HouseholdPeople> _people;
  late Future<List<ListSummary>> _lists;
  bool _expanded = false;
  bool _visible = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(HouseholdHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
  }

  void _load() {
    _dashboard = widget.auth.dashboard();
    _reviews = widget.auth.candidates();
    _cashflow = widget.auth.monthlyCashflow();
    _bills = widget.auth.bills();
    _people = widget.auth.people();
    _lists = ListsRepository(widget.auth).lists();
  }

  Future<void> _refresh() async {
    setState(_load);
    await Future.wait([
      _dashboard.then<void>((_) {}, onError: (Object _) {}),
      _reviews.then<void>((_) {}, onError: (Object _) {}),
      _bills.then<void>((_) {}, onError: (Object _) {}),
      _cashflow.then<void>((_) {}, onError: (Object _) {}),
      _people.then<void>((_) {}, onError: (Object _) {}),
      _lists.then<void>((_) {}, onError: (Object _) {}),
    ]);
  }

  Future<void> _invite() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      builder: (_) => InviteSheet(auth: widget.auth),
    );
    if (saved == true && mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.auth.session;
    final canInvite = const {
      'owner',
      'admin',
    }.contains(session?.household?.role);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: SingleChildScrollView(
          key: const PageStorageKey('household-home'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const BrandMark(size: 32),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Rumah kita',
                          style: TextStyle(
                            color: AppColors.mutedInk,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          session?.household?.name ?? 'Rumah tangga',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: MediaQuery.sizeOf(context).width < 360
                                ? 16
                                : 19,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Buka profil',
                    onPressed: widget.onProfile,
                    icon: const Icon(Icons.account_circle_outlined),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _HomeCard(
                color: _sage,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Total aset keluarga',
                            style: TextStyle(
                              color: AppColors.mutedInk,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: _visible
                              ? 'Sembunyikan jumlah'
                              : 'Tampilkan jumlah',
                          onPressed: () => setState(() => _visible = !_visible),
                          icon: Icon(
                            _visible
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            color: _slate,
                          ),
                        ),
                      ],
                    ),
                    FutureBuilder<Dashboard>(
                      future: _dashboard,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return _InlineRetry(
                            message: 'Saldo belum dapat dimuat.',
                            onRetry: _refresh,
                          );
                        }
                        if (!snapshot.hasData) {
                          return const _LoadingLine('Memuat saldo…');
                        }
                        final data = snapshot.data!;
                        final currencies = data.currencies;
                        Widget amount(
                          String currency, {
                          bool primary = false,
                        }) => Text(
                          _visible
                              ? Money(
                                  atomic: data.totalsByCurrency[currency] ?? 0,
                                  currency: currency,
                                  minorUnit: defaultMinorUnit(currency),
                                ).format()
                              : '••••••',
                          style: TextStyle(
                            fontSize: primary
                                ? (MediaQuery.sizeOf(context).width < 360
                                      ? 22
                                      : 26)
                                : 18,
                            height: 1.3,
                            fontWeight: FontWeight.w700,
                            color: _slate,
                          ),
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            amount(currencies.first, primary: true),
                            if (currencies.length > 1) ...[
                              const SizedBox(height: 4),
                              amount(currencies[1]),
                            ],
                            if (data.isEmpty)
                              const Padding(
                                padding: EdgeInsets.only(top: 8),
                                child: Text(
                                  'Belum ada catatan. Tambahkan akun untuk mulai.',
                                  style: TextStyle(
                                    color: AppColors.mutedInk,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            _DetailSize(
                              duration: duration,
                              alignment: Alignment.topLeft,
                              curve: Curves.easeInOut,
                              child: _expanded
                                  ? Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          for (final currency
                                              in currencies.skip(2))
                                            amount(currency),
                                          const Text(
                                            'Mata uang tetap terpisah, tanpa konversi.',
                                            style: TextStyle(
                                              color: AppColors.mutedInk,
                                              fontSize: 12,
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: () =>
                                                widget.onFinance(3),
                                            child: const Text(
                                              'Lihat akun dan aset',
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  : const SizedBox(width: double.infinity),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  setState(() => _expanded = !_expanded),
                              icon: AnimatedRotation(
                                turns: _expanded ? .5 : 0,
                                duration: duration,
                                child: const Icon(Icons.expand_more, size: 20),
                              ),
                              label: Text(
                                _expanded ? 'Tutup rincian' : 'Rincian aset',
                              ),
                              style: TextButton.styleFrom(
                                textStyle: const TextStyle(
                                  fontFamily: 'NotoSans',
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                                foregroundColor: _slate,
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(48, 48),
                              ),
                            ),
                          ],
                        );
                      },
                    ),

                    FutureBuilder<MonthlyCashflow>(
                      future: _cashflow,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return _InlineRetry(
                            message: 'Ringkasan bulan ini belum termuat.',
                            onRetry: _refresh,
                          );
                        }
                        final flow = snapshot.data;
                        if (flow == null) {
                          return const _LoadingLine('Memuat ringkasan…');
                        }
                        Widget line(String label, Money money) => Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          spacing: 8,
                          children: [
                            Text(
                              label,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppColors.mutedInk,
                              ),
                            ),
                            Text(
                              _visible ? money.format() : '••••••',
                              style: const TextStyle(
                                fontSize: 14,
                                color: _slate,
                                fontWeight: FontWeight.w700,
                                fontFeatures: tabularNumbers,
                              ),
                            ),
                          ],
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            line('Pengeluaran bulan ini', flow.expense),
                            const SizedBox(height: 6),
                            line('Sisa bulan ini', flow.net),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: _apricot,
                        foregroundColor: AppColors.deepClay,
                        minimumSize: const Size(48, 48),
                        textStyle: const TextStyle(
                          fontFamily: 'NotoSans',
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      onPressed: () async {
                        if (await widget.onRecord() && mounted) {
                          await _refresh();
                        }
                      },
                      icon: const Icon(Icons.add, size: 20),
                      label: const Text('Catat uang'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                children: [
                  FutureBuilder<CandidateList>(
                    future: _reviews,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return _InlineRetry(
                          message: 'Tinjauan belum dapat dimuat.',
                          onRetry: _refresh,
                        );
                      }
                      if (!snapshot.hasData) {
                        return const _LoadingLine('Memeriksa usulan…');
                      }
                      final count = snapshot.data!.items.length;
                      if (count == 0) return const SizedBox.shrink();
                      return TextButton.icon(
                        onPressed: () => widget.onFinance(2),
                        icon: const Icon(Icons.fact_check_outlined, size: 19),
                        label: Text('Tinjau $count usulan'),
                        style: TextButton.styleFrom(
                          textStyle: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                          alignment: Alignment.centerLeft,
                          foregroundColor: AppColors.deepClay,
                          minimumSize: const Size(48, 48),
                          padding: EdgeInsets.zero,
                        ),
                      );
                    },
                  ),

                  FutureBuilder<RecurringBillList>(
                    future: _bills,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return _InlineRetry(
                          message: 'Tagihan belum termuat.',
                          onRetry: _refresh,
                        );
                      }
                      final n = snapshot.data?.unpaidCount;
                      if (n == null || n == 0) return const SizedBox.shrink();
                      return TextButton.icon(
                        onPressed: () => widget.onFinance(5),
                        style: TextButton.styleFrom(
                          textStyle: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.receipt_long_outlined, size: 19),
                        label: Text('$n tagihan tersisa'),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _ListsCard(
                lists: _lists,
                onOpen: widget.onLists,
                onRetry: _refresh,
              ),
              const SizedBox(height: 16),
              FutureBuilder<HouseholdPeople>(
                future: _people,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return _InlineRetry(
                      message: 'Anggota belum dapat dimuat.',
                      onRetry: _refresh,
                    );
                  }
                  final people = snapshot.data;
                  if (people == null) {
                    return const _LoadingLine('Memuat anggota…');
                  }
                  return Row(
                    children: [
                      Expanded(
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Anggota keluarga',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            [
                              for (final member in people.members)
                                member.isYou ? 'Kamu' : member.displayName,
                              if (people.invites.isNotEmpty)
                                '${people.invites.length} undangan menunggu',
                              if (people.members.isEmpty) 'Lihat anggota',
                            ].join(' · '),
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => PeopleScreen(auth: widget.auth),
                            ),
                          ),
                        ),
                      ),
                      if (canInvite)
                        IconButton(
                          tooltip: 'Undang anggota',
                          onPressed: _invite,
                          icon: const Icon(Icons.person_add_alt_1_outlined),
                        ),
                    ],
                  );
                },
              ),
              const Divider(color: AppColors.hairline),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.location_on_outlined, color: _slate),
                title: const Text(
                  'Lokasi keluarga',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text('Hanya berbagi saat kamu mulai'),
                trailing: const Tooltip(
                  message: 'Buka lokasi',
                  child: Icon(Icons.chevron_right),
                ),
                onTap: () => Navigator.pushNamed(context, '/location'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeCard extends StatelessWidget {
  const _HomeCard({required this.color, required this.child});
  final Color color;
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(20),
    ),
    child: child,
  );
}

class _DetailSize extends StatelessWidget {
  const _DetailSize({
    required this.duration,
    required this.alignment,
    required this.curve,
    required this.child,
  });
  final Duration duration;
  final Alignment alignment;
  final Curve curve;
  final Widget child;
  @override
  Widget build(BuildContext context) => duration == Duration.zero
      ? child
      : AnimatedSize(
          duration: duration,
          alignment: alignment,
          curve: curve,
          child: child,
        );
}

class _LoadingLine extends StatelessWidget {
  const _LoadingLine(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        label,
        style: const TextStyle(color: AppColors.mutedInk, fontSize: 13),
      ),
    ),
  );
}

class _InlineRetry extends StatelessWidget {
  const _InlineRetry({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        message,
        style: const TextStyle(color: AppColors.mutedInk, fontSize: 13),
      ),
      TextButton(onPressed: onRetry, child: const Text('Coba lagi')),
    ],
  );
}

class FinanceBalanceCard extends StatelessWidget {
  const FinanceBalanceCard({
    super.key,
    required this.dashboard,
    required this.visible,
    required this.onToggle,
    this.debts,
    this.onOpenDebts,
  });
  final Dashboard dashboard;
  final bool visible;
  final VoidCallback onToggle;
  final DebtList? debts;
  final VoidCallback? onOpenDebts;

  @override
  Widget build(BuildContext context) {
    final baseCurrency = dashboard.household.baseCurrency;
    final minor = defaultMinorUnit(baseCurrency);
    final totalAssetAtomic = dashboard.totalsByCurrency[baseCurrency] ?? 0;
    final payableAtomic = debts?.payableByCurrency[baseCurrency] ?? 0;
    final receivableAtomic = debts?.receivableByCurrency[baseCurrency] ?? 0;
    final hasDebtSummary = payableAtomic > 0 || receivableAtomic > 0;
    final netWorth = Money(
      atomic: totalAssetAtomic - payableAtomic + receivableAtomic,
      currency: baseCurrency,
      minorUnit: minor,
    );

    return _HomeCard(
      color: _sage,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.account_balance_wallet_outlined,
                color: _slate,
                size: 22,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Total aset',
                  style: TextStyle(
                    color: AppColors.mutedInk,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: visible ? 'Sembunyikan jumlah' : 'Tampilkan jumlah',
                onPressed: onToggle,
                icon: Icon(
                  visible
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  color: _slate,
                  size: 21,
                ),
              ),
            ],
          ),
          for (final currency in dashboard.currencies)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: visible
                  ? CountUpMoney(
                      money: dashboard.totalIn(currency),
                      style: TextStyle(
                        fontSize: currency == dashboard.currencies.first
                            ? 25
                            : 20,
                        height: 1.25,
                        color: _slate,
                        fontWeight: FontWeight.w700,
                        fontFeatures: tabularNumbers,
                      ),
                    )
                  : Text(
                      '••••••',
                      style: TextStyle(
                        fontSize: currency == dashboard.currencies.first
                            ? 25
                            : 20,
                        height: 1.25,
                        color: _slate,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
          if (hasDebtSummary) ...[
            const SizedBox(height: 12),
            const Divider(height: 1, color: AppColors.hairline),
            const SizedBox(height: 10),
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onOpenDebts,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 8,
                      children: [
                        const Text(
                          'Kekayaan bersih (setelah utang)',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.mutedInk,
                          ),
                        ),
                        Text(
                          visible ? netWorth.format() : '••••••',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: _slate,
                            fontFeatures: tabularNumbers,
                          ),
                        ),
                      ],
                    ),
                    if (payableAtomic > 0) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        spacing: 8,
                        children: [
                          const Text(
                            'Sisa utang aktif',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: AppColors.mutedInk,
                            ),
                          ),
                          Text(
                            visible
                                ? Money(
                                    atomic: payableAtomic,
                                    currency: baseCurrency,
                                    minorUnit: minor,
                                  ).format()
                                : '••••••',
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.deepClay,
                              fontFeatures: tabularNumbers,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
          if (dashboard.isEmpty || dashboard.currencies.length > 1) ...[
            const SizedBox(height: 10),
            Text(
              dashboard.isEmpty
                  ? 'Belum ada akun. Tambahkan akun untuk mulai mencatat.'
                  : 'Mata uang ditampilkan terpisah.',
              style: const TextStyle(
                color: AppColors.mutedInk,
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class FinanceScreen extends StatefulWidget {
  const FinanceScreen({
    super.key,
    required this.auth,
    this.initialDestination = 0,
    this.active = true,
  });
  final AuthRepository auth;
  final int initialDestination;
  final bool active;
  @override
  State<FinanceScreen> createState() => FinanceScreenState();
}

class FinanceScreenState extends State<FinanceScreen> {
  late int _index = widget.initialDestination;
  late Future<CandidateList> _reviews = widget.auth.candidates();
  String? _historyAccountId;
  String? _historyCategoryId;
  String? _historyMonth;
  late final _visited = <int>{_index};
  int _billRequest = 0;
  int _historyRequest = 0;
  int _revision = 0;
  String? _billMonth;

  @override
  void didUpdateWidget(FinanceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _reviews = widget.auth.candidates();
    }
  }

  bool get _canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(widget.auth.session?.household?.role);

  void select(
    int index, {
    String? accountId,
    String? categoryId,
    String? month,
  }) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _visited.add(index);
      _index = index;
      if (index == 5 && month != null) {
        _billMonth = month;
        _billRequest++;
      }
      if (index == 1 &&
          (accountId != null || categoryId != null || month != null)) {
        _historyRequest++;
        _historyAccountId = accountId;
        _historyCategoryId = categoryId;
        _historyMonth = month;
      }
      if (widget.active) _reviews = widget.auth.candidates();
    });
  }

  bool backToOverview() {
    if (_index == 0) return false;
    select(0);
    return true;
  }

  Future<void> _quickRecord() async {
    final saved = await showQuickRecordSheet(
      context,
      widget.auth,
      initialAccountId: _index == 1 ? _historyAccountId : null,
    );
    if (saved && mounted) {
      setState(() {
        _revision++;
        _reviews = widget.auth.candidates();
      });
    }
  }

  Widget _page(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    final active = widget.active && _index == i;
    return TickerMode(
      enabled: active,
      child: ExcludeFocus(
        excluding: !active,
        child: switch (i) {
          1 => LedgerScreen(
            key: ValueKey(_historyRequest),
            auth: widget.auth,
            view: LedgerView.history,
            initialAccountId: _historyAccountId,
            initialCategoryId: _historyCategoryId,
            initialMonth: _historyMonth,
            active: active,
            revision: _revision,
          ),
          2 => ReviewScreen(
            auth: widget.auth,
            active: active,
            onChanged: () {
              if (mounted) setState(() => _reviews = widget.auth.candidates());
            },
          ),
          3 => LedgerScreen(
            auth: widget.auth,
            view: LedgerView.accounts,
            active: active,
            revision: _revision,
            onOpenAccountHistory: (id) => select(1, accountId: id),
          ),
          4 => DebtsScreen(
            auth: widget.auth,
            standalone: false,
            active: active,
          ),
          5 => BillsScreen(
            key: ValueKey(_billRequest),
            repository: widget.auth,
            embedded: true,
            active: active,
            initialMonth: _billMonth,
          ),
          _ => HomeScreen(
            auth: widget.auth,
            financeOverview: true,
            active: active,
            revision: _revision,
            onOpenDebts: () => select(4),
            onOpenBills: (month) => select(5, month: month),
            onOpenCategoryHistory: (categoryId, month) =>
                select(1, categoryId: categoryId, month: month),
          ),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canRecord = _canWrite && (_index == 0 || _index == 1 || _index == 3);
    return Scaffold(
      backgroundColor: AppColors.paper,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            FutureBuilder<CandidateList>(
              future: _reviews,
              builder: (context, snapshot) => FinanceNavigation(
                selected: _index,
                onSelect: select,
                pending: snapshot.data?.items.length ?? 0,
                onRecord: canRecord ? _quickRecord : null,
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _index,
                children: [
                  for (var i = 0; i < FinanceNavigation.labels.length; i++)
                    _page(i),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Beranda's window into Daftar: what is still to buy, with Tunas in its bakul.
class _ListsCard extends StatelessWidget {
  const _ListsCard({
    required this.lists,
    required this.onOpen,
    required this.onRetry,
  });
  final Future<List<ListSummary>> lists;
  final ValueChanged<String?>? onOpen;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ListSummary>>(
    future: lists,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final checklists = data?.where((l) => !l.isNote).toList() ?? const [];
      final open = checklists.fold<int>(0, (n, l) => n + l.openCount);
      final busiest = checklists.where((l) => l.openCount > 0).toList()
        ..sort((a, b) => b.openCount.compareTo(a.openCount));
      final String title;
      final String detail;
      if (snapshot.hasError) {
        title = 'Daftar belum termuat';
        detail = '';
      } else if (data == null) {
        title = 'Memuat daftar…';
        detail = '';
      } else if (data.isEmpty) {
        title = 'Belum ada daftar';
        detail = 'Catat belanjaan bareng, dari HP masing-masing.';
      } else if (open == 0) {
        title = 'Belanjaan beres';
        detail = 'Tidak ada barang yang menunggu dibeli.';
      } else {
        title = '${busiest.first.openCount} barang belum dibeli';
        detail = busiest.first.preview.take(3).join(' · ');
      }
      return Material(
        color: const Color(0xFFFFF1E6),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: snapshot.hasError
              ? onRetry
              : () => onOpen?.call(busiest.firstOrNull?.id),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        busiest.firstOrNull?.name ?? 'Daftar belanja',
                        style: TextStyle(
                          color: AppColors.deepClay,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (detail.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.mutedInk,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        snapshot.hasError ? 'Coba lagi' : 'Buka daftar',
                        style: const TextStyle(
                          color: AppColors.deepClay,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                Tunas(
                  size: 68,
                  inBasket: true,
                  mood: snapshot.hasError
                      ? TunasMood.puzzled
                      : data == null
                      ? TunasMood.sleepy
                      : TunasMood.idle,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// How the month's spending sits against the budgets the household set, told
/// by Tunas. Every word and mood comes from the categories' real numbers.
class BudgetMoodCard extends StatelessWidget {
  const BudgetMoodCard({super.key, required this.spending, this.onOpen});
  final MonthlySpending spending;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final budgeted = spending.items
        .where((c) => (c.budgetAtomic ?? 0) > 0)
        .toList();
    if (budgeted.isEmpty) {
      return Material(
        color: const Color(0xFFF1F6EF),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 12, 16),
            child: Row(
              children: [
                const Tunas(size: 78),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      Text(
                        'Pasang anggaran bulanan',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Beri batas per kategori, lalu Tunas mengabari saat pengeluaran mendekati batas.',
                        style: TextStyle(
                          color: AppColors.mutedInk,
                          fontSize: 13,
                          height: 1.4,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        'Atur anggaran',
                        style: TextStyle(
                          color: AppColors.forest,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final over = budgeted
        .where((c) => c.spentAtomic > c.budgetAtomic!)
        .map((c) => c.name)
        .toList();
    final near = budgeted
        .where(
          (c) =>
              c.spentAtomic <= c.budgetAtomic! &&
              c.spentAtomic >= c.budgetAtomic! * 3 ~/ 4,
        )
        .map((c) => c.name)
        .toList();
    final spent = budgeted.fold<int>(0, (n, c) => n + c.spentAtomic);
    final limit = budgeted.fold<int>(0, (n, c) => n + c.budgetAtomic!);
    final share = limit == 0 ? 0.0 : spent / limit;
    final TunasMood mood;
    final String title;
    final String detail;
    final Color ground;
    if (over.isNotEmpty) {
      mood = TunasMood.puzzled;
      title = 'Ada anggaran yang lewat';
      detail = 'Lewat: ${_names(over)}.';
      ground = const Color(0xFFFBE3D7);
    } else if (near.isNotEmpty) {
      mood = TunasMood.puzzled;
      title = 'Hampir sampai batas';
      detail = 'Sudah 75% atau lebih: ${_names(near)}.';
      ground = const Color(0xFFFFF1E6);
    } else {
      mood = TunasMood.wave;
      title = 'Anggaran aman';
      detail = 'Semua kategori masih di bawah 75% anggaran bulan ini.';
      ground = _sage;
    }
    return Material(
      color: ground,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 16),
          child: Row(
            children: [
              Tunas(size: 78, mood: mood),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      detail,
                      style: const TextStyle(
                        color: AppColors.mutedInk,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Semantics(
                      label:
                          '${(share * 100).round()} persen dari total anggaran terpakai',
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: share.clamp(0.0, 1.0)),
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 900),
                          curve: Curves.easeOutCubic,
                          builder: (context, value, _) =>
                              LinearProgressIndicator(
                                value: value,
                                minHeight: 8,
                                color: over.isNotEmpty || near.isNotEmpty
                                    ? AppColors.deepClay
                                    : AppColors.forest,
                                backgroundColor: Colors.white,
                              ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _names(List<String> names) => names.length <= 2
      ? names.join(' dan ')
      : '${names.take(2).join(', ')}, dan ${names.length - 2} lainnya';
}

/// A money figure that counts up from zero the first time it appears.
class CountUpMoney extends StatelessWidget {
  const CountUpMoney({super.key, required this.money, required this.style});
  final Money money;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return Text(money.format(), style: style);
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      builder: (context, t, _) => Text(
        Money(
          atomic: (money.atomic * t).round(),
          currency: money.currency,
          minorUnit: money.minorUnit,
        ).format(),
        style: style,
      ),
    );
  }
}
