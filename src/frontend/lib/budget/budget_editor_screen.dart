import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../finance/finance_tokens.dart';
import '../main.dart';
import 'budget_repository.dart';

/// The whole plan on one page: the monthly cap, then an amount per pot.
class BudgetEditorScreen extends StatefulWidget {
  const BudgetEditorScreen({
    super.key,
    required this.auth,
    required this.budget,
  });
  final AuthRepository auth;
  final BudgetOverview budget;

  @override
  State<BudgetEditorScreen> createState() => _BudgetEditorScreenState();
}

class _PotField {
  _PotField(this.draft, String amount)
    : amount = TextEditingController(text: amount);
  final BudgetPotDraft draft;
  final TextEditingController amount;
  final focus = FocusNode();

  void dispose() {
    amount.dispose();
    focus.dispose();
  }
}

class _BudgetEditorScreenState extends State<BudgetEditorScreen> {
  late final _repository = BudgetRepository(widget.auth);
  late final _limit = TextEditingController(
    text: _amount(widget.budget.plan?.limitAtomic),
  );
  late final List<_PotField> _pots = [
    if (widget.budget.plan case final plan?)
      for (final pot in plan.pots)
        _PotField(BudgetPotDraft.from(pot), _amount(pot.limitAtomic))
    else
      _PotField(
        BudgetPotDraft(name: 'Lain-lain', limitAtomic: null, isCatchAll: true),
        '',
      ),
  ];
  late Future<List<SpendingCategory>> _categories = _loadCategories();
  bool _dirty = false;
  bool _saving = false;
  String? _error;

  Future<List<SpendingCategory>> _loadCategories() async => [
    for (final category in await widget.auth.categories())
      if (category.type == 'expense') category,
  ];

  @override
  void dispose() {
    _limit.dispose();
    for (final pot in _pots) {
      pot.dispose();
    }
    super.dispose();
  }

  /// The amount without its currency symbol, as the fields show it.
  String _amount(int? atomic) => atomic == null
      ? ''
      : widget.budget
            .money(atomic)
            .format()
            .replaceFirst(RegExp(r'^\S+\s+'), '');

  int? _parse(TextEditingController field) =>
      parseMoneyInput(field.text, widget.budget.minorUnit);

  int get _shared =>
      _pots.fold(0, (total, pot) => total + (_parse(pot.amount) ?? 0));

  /// Next on the keyboard goes from amount to amount, past the names between.
  void _focusAfter(_PotField? field) {
    final next = field == null ? 0 : _pots.indexOf(field) + 1;
    if (next < _pots.length) {
      _pots[next].focus.requestFocus();
    } else {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  void _changed() => setState(() {
    _dirty = true;
    _error = null;
  });

  Future<void> _save() async {
    final limit = _parse(_limit);
    if (limit == null || limit <= 0) {
      setState(() => _error = 'Isi batas belanja sebulan dulu.');
      return;
    }
    for (final pot in _pots) {
      final amount = _parse(pot.amount);
      if (amount == null || amount <= 0) {
        setState(() => _error = 'Isi jumlah untuk ${pot.draft.name}.');
        return;
      }
      pot.draft.limitAtomic = amount;
    }
    if (_shared > limit) {
      setState(
        () => _error =
            'Pembagian pos lebih ${widget.budget.money(_shared - limit).format()} dari batas sebulan.',
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _repository.save(
        version: widget.budget.plan?.version ?? 0,
        limitAtomic: limit,
        pots: [for (final pot in _pots) pot.draft],
      );
      if (!mounted) return;
      _dirty = false;
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is ApiException && error.code == 'budget_changed'
            ? 'Anggaran baru saja diubah anggota lain. Tutup halaman ini, muat ulang, lalu ubah lagi.'
            : describeAuthError(error);
      });
    }
  }

  Future<void> _editPot(
    _PotField? field,
    List<SpendingCategory> categories,
  ) async {
    // Closing the sheet hands focus back to the last field, which would bring
    // the keyboard up over the list and send stray digits into an amount.
    FocusManager.instance.primaryFocus?.unfocus();
    final result = await showModalBottomSheet<_PotResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _PotSheet(
        pot: field?.draft,
        categories: categories,
        otherPots: [
          for (final pot in _pots)
            if (pot != field) pot.draft,
        ],
      ),
    );
    if (result == null || !mounted) return;
    if (result.delete) {
      setState(() => _pots.remove(field));
      // The field may still be mounted for the frame being replaced.
      WidgetsBinding.instance.addPostFrameCallback((_) => field!.dispose());
    } else {
      for (final pot in _pots) {
        if (pot != field) pot.draft.categoryIds.removeAll(result.categoryIds);
      }
      if (field == null) {
        _pots.insert(
          _pots.indexWhere((pot) => pot.draft.isCatchAll),
          _PotField(
            BudgetPotDraft(
              name: result.name,
              limitAtomic: null,
              kind: result.kind,
              categoryIds: result.categoryIds,
            ),
            '',
          ),
        );
      } else {
        field.draft
          ..name = result.name
          ..kind = result.kind
          ..categoryIds.clear()
          ..categoryIds.addAll(result.categoryIds);
      }
    }
    _changed();
  }

  Future<bool> _confirmDiscard() async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: const Text('Buang perubahan?'),
          content: const Text('Perubahan anggaran belum disimpan.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Lanjut mengubah'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.clay),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Buang'),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_dirty,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || _saving) return;
      if (await _confirmDiscard() && context.mounted) {
        setState(() => _dirty = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) Navigator.pop(context);
        });
      }
    },
    child: Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        title: const Text('Atur anggaran'),
        backgroundColor: AppColors.surface,
      ),
      body: FutureBuilder<List<SpendingCategory>>(
        future: _categories,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const DataStateView(
              icon: Icons.savings_outlined,
              title: 'Menyiapkan anggaran',
              message: 'Memuat kategori pengeluaran.',
              loading: true,
            );
          }
          if (snapshot.hasError) {
            return DataStateView(
              icon: Icons.cloud_off_outlined,
              title: 'Kategori belum dapat dimuat',
              message: describeAuthError(snapshot.error!),
              actionLabel: 'Coba lagi',
              onAction: () => setState(() => _categories = _loadCategories()),
            );
          }
          return _form(snapshot.data!);
        },
      ),
    ),
  );

  Widget _form(List<SpendingCategory> categories) {
    final names = {for (final c in categories) c.id: c.name};
    final claimed = {for (final pot in _pots) ...pot.draft.categoryIds};
    final symbol = widget.budget.money(0).symbol;
    return Column(
      children: [
        Expanded(
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            children: [
              TextField(
                key: const Key('budget-limit'),
                controller: _limit,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  if (widget.budget.minorUnit == 0) const ThousandsFormatter(),
                ],
                onChanged: (_) => _changed(),
                textInputAction: TextInputAction.next,
                onEditingComplete: () => _focusAfter(null),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: FinanceColors.slate,
                  fontFeatures: tabularNumbers,
                ),
                decoration: InputDecoration(
                  labelText: 'Batas belanja sebulan',
                  prefixText: '$symbol ',
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'Bagi ke pos',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 2),
              const Text(
                'Ketuk nama pos untuk memilih kategorinya.',
                style: TextStyle(color: AppColors.mutedInk),
              ),
              const SizedBox(height: 8),
              for (final pot in _pots)
                _PotEditorRow(
                  key: ObjectKey(pot),
                  field: pot,
                  symbol: symbol,
                  minorUnit: widget.budget.minorUnit,
                  caption: _caption(pot.draft, names, claimed),
                  onChanged: _changed,
                  onNext: () => _focusAfter(pot),
                  onOpen: () => _editPot(pot, categories),
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _editPot(null, categories),
                icon: const Icon(Icons.add, size: 20),
                label: const Text('Tambah pos'),
              ),
            ],
          ),
        ),
        _footer(),
      ],
    );
  }

  String _caption(
    BudgetPotDraft pot,
    Map<String, String> names,
    Set<String> claimed,
  ) {
    final own = [
      for (final id in pot.categoryIds)
        if (names[id] != null) names[id]!,
    ]..sort();
    final parts = [
      if (pot.isCatchAll)
        '${names.keys.where((id) => !claimed.contains(id)).length} kategori yang tidak masuk pos lain'
      else if (own.isEmpty)
        'Belum ada kategori'
      else
        own.join(', '),
      if (pot.kind == PotKind.monthly) 'dibayar bulanan',
      if (pot.kind == PotKind.goal) 'target',
    ];
    return parts.join(', ');
  }

  Widget _footer() {
    final limit = _parse(_limit) ?? 0;
    final left = limit - _shared;
    final money = widget.budget.money;
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.hairline)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                limit == 0
                    ? 'Sudah dibagi ${money(_shared).format()}'
                    : left < 0
                    ? 'Lebih ${money(-left).format()} dari batas'
                    : left == 0
                    ? 'Semua sudah dibagi'
                    : 'Belum dibagi ${money(left).format()}',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: limit > 0 && left < 0
                      ? AppColors.deepClay
                      : AppColors.ink,
                  fontFeatures: tabularNumbers,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppColors.deepClay),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Menyimpan...' : 'Simpan anggaran'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PotEditorRow extends StatelessWidget {
  const _PotEditorRow({
    super.key,
    required this.field,
    required this.symbol,
    required this.minorUnit,
    required this.caption,
    required this.onChanged,
    required this.onNext,
    required this.onOpen,
  });

  final _PotField field;
  final String symbol;
  final int minorUnit;
  final String caption;
  final VoidCallback onChanged;
  final VoidCallback onNext;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 10),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: AppColors.hairline)),
    ),
    child: Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          field.draft.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(
                        Icons.edit_outlined,
                        size: 16,
                        color: AppColors.forest,
                      ),
                    ],
                  ),
                  Text(
                    caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: AppColors.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 144,
          child: TextField(
            key: ValueKey('budget-pot-${field.draft.name}'),
            controller: field.amount,
            focusNode: field.focus,
            onEditingComplete: onNext,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.end,
            textInputAction: TextInputAction.next,
            inputFormatters: [if (minorUnit == 0) const ThousandsFormatter()],
            onChanged: (_) => onChanged(),
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: FinanceColors.slate,
              fontFeatures: tabularNumbers,
            ),
            decoration: InputDecoration(
              isDense: true,
              prefixText: '$symbol ',
              hintText: '0',
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 14,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _PotResult {
  const _PotResult({
    this.name = '',
    this.kind = PotKind.daily,
    this.categoryIds = const {},
    this.delete = false,
  });
  final String name;
  final PotKind kind;
  final Set<String> categoryIds;
  final bool delete;
}

class _PotSheet extends StatefulWidget {
  const _PotSheet({
    required this.pot,
    required this.categories,
    required this.otherPots,
  });

  final BudgetPotDraft? pot;
  final List<SpendingCategory> categories;
  final List<BudgetPotDraft> otherPots;

  @override
  State<_PotSheet> createState() => _PotSheetState();
}

class _PotSheetState extends State<_PotSheet> {
  late final _name = TextEditingController(text: widget.pot?.name);
  late PotKind _kind = widget.pot?.kind ?? PotKind.daily;
  late final Set<String> _picked = {...?widget.pot?.categoryIds};
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) {
      setState(() => _error = 'Beri nama pos ini.');
      return;
    }
    if (widget.otherPots.any(
      (pot) => pot.name.toLowerCase() == name.toLowerCase(),
    )) {
      setState(() => _error = 'Nama itu sudah dipakai pos lain.');
      return;
    }
    Navigator.pop(
      context,
      _PotResult(name: name, kind: _kind, categoryIds: _picked),
    );
  }

  @override
  Widget build(BuildContext context) {
    final catchAll = widget.pot?.isCatchAll ?? false;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.pot == null ? 'Pos baru' : 'Ubah pos',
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
            const SizedBox(height: 8),
            TextField(
              key: const Key('budget-pot-name'),
              controller: _name,
              autofocus: widget.pot == null,
              maxLength: 80,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Nama pos',
                hintText: 'Misalnya Jajan + Minuman',
                counterText: '',
                errorText: _error,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            const SizedBox(height: 18),
            if (catchAll)
              const Text(
                'Pos ini menampung semua kategori yang tidak masuk pos lain, juga transaksi tanpa kategori.',
                style: TextStyle(color: AppColors.mutedInk, height: 1.45),
              )
            else ...[
              const Text(
                'Kategori di pos ini',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 2,
                children: [
                  for (final category in widget.categories) _chip(category),
                ],
              ),
              const SizedBox(height: 6),
              const SizedBox(height: 12),
              const Text(
                'Sifat pos',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              RadioGroup<PotKind>(
                groupValue: _kind,
                onChanged: (value) => setState(() => _kind = value ?? _kind),
                child: Column(
                  children: [
                    for (final (kind, title, detail) in const [
                      (
                        PotKind.daily,
                        'Belanja harian',
                        'Dinilai tiap minggu, seperti makan atau transportasi.',
                      ),
                      (
                        PotKind.monthly,
                        'Dibayar sekali sebulan',
                        'Dinilai per bulan, seperti listrik atau langganan.',
                      ),
                      (
                        PotKind.goal,
                        'Target',
                        'Yang ingin dicapai, seperti sedekah atau tabungan.',
                      ),
                    ])
                      RadioListTile<PotKind>(
                        value: kind,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          title,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          detail,
                          style: const TextStyle(
                            color: AppColors.mutedInk,
                            fontSize: 13,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(onPressed: _done, child: const Text('Selesai')),
            if (widget.pot != null && !catchAll) ...[
              const SizedBox(height: 6),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.deepClay,
                ),
                onPressed: () =>
                    Navigator.pop(context, const _PotResult(delete: true)),
                child: const Text('Hapus pos'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(SpendingCategory category) {
    final picked = _picked.contains(category.id);
    final owner = widget.otherPots
        .where((pot) => pot.categoryIds.contains(category.id))
        .firstOrNull;
    return FilterChip(
      label: Text(
        owner != null && !picked
            ? '${category.name} (${owner.name})'
            : category.name,
      ),
      selected: picked,
      showCheckmark: true,
      checkmarkColor: AppColors.forest,
      selectedColor: FinanceColors.sage,
      backgroundColor: AppColors.surface,
      labelStyle: TextStyle(
        color: picked ? AppColors.forest : AppColors.ink,
        fontWeight: picked ? FontWeight.w700 : FontWeight.w500,
      ),
      side: BorderSide(color: picked ? AppColors.forest : AppColors.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      materialTapTargetSize: MaterialTapTargetSize.padded,
      onSelected: (value) => setState(
        () => value ? _picked.add(category.id) : _picked.remove(category.id),
      ),
    );
  }
}
