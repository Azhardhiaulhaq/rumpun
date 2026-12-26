import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart' show AppColors, describeAuthError;
import '../pantry/cookbook.dart';
import '../receipts/receipt_entry.dart';
import '../tunas/tunas.dart';
import 'stock_item_sheet.dart';
import 'stock_repository.dart';

/// A tap that the server has not confirmed yet. Its key survives a retry.
class _Change {
  _Change(this.clientId, this.delta);
  final String clientId;
  final double delta;
}

/// Taps on one item, sent one request at a time and in order.
class _Queue {
  _Change? sending;
  double waiting = 0;
  bool busy = false;
  bool failed = false;

  double get unsaved => (sending?.delta ?? 0) + waiting;
}

/// Stok: soap, tissue, and other goods that are not food, with what to buy first.
class StockScreen extends StatefulWidget {
  const StockScreen({
    super.key,
    required this.auth,
    required this.canEdit,
    this.onListsChanged,
    this.onReceiptSaved,
  });
  final AuthRepository auth;
  final bool canEdit;

  /// Called after goods were added to a shopping list.
  final VoidCallback? onListsChanged;
  final VoidCallback? onReceiptSaved;

  @override
  State<StockScreen> createState() => StockScreenState();
}

class StockScreenState extends State<StockScreen> {
  late final _repo = StockRepository(widget.auth);
  final _queues = <String, _Queue>{};
  Map<String, StockItem>? _items;

  // Fixed until the next refresh: a row that jumped to another section while
  // someone taps + would put the next tap on a different item.
  List<(String, List<String>)> _sections = const [];
  StockListRef? _shoppingList;
  Object? _error;
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final stock = await _repo.stock();
      if (mounted) setState(() => _show(stock));
    } catch (error) {
      if (!mounted) return;
      if (_items != null) _toast(describeAuthError(error));
      setState(() => _error = error);
    }
  }

  void _show(Stock stock) {
    _error = null;
    _shoppingList = stock.shoppingList;
    _items = {
      for (final item in stock.items)
        item.id: item.withQuantity(
          max(0, item.quantity + (_queues[item.id]?.unsaved ?? 0)),
        ),
    };
    final toBuy = [
      for (final item in stock.items)
        if (item.status != StockStatus.ok) item.id,
    ];
    _sections = [
      if (toBuy.isNotEmpty) ('Perlu dibeli', toBuy),
      for (final group in StockGroup.all)
        if (stock.items.any(
          (i) => i.status == StockStatus.ok && StockGroup.of(i.group) == group,
        ))
          (
            group.label,
            [
              for (final item in stock.items)
                if (item.status == StockStatus.ok &&
                    StockGroup.of(item.group) == group)
                  item.id,
            ],
          ),
    ];
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _tap(StockItem item, int direction) {
    // Half a bottle left: "use one" uses the half.
    final delta = direction < 0 ? -min(1.0, item.quantity) : 1.0;
    if (delta == 0) return;
    HapticFeedback.selectionClick();
    final queue = _queues.putIfAbsent(item.id, _Queue.new);
    setState(() {
      queue.waiting += delta;
      _items![item.id] = item.withQuantity(item.quantity + delta);
    });
    _send(item.id, queue);
  }

  Future<void> _send(String id, _Queue queue) async {
    if (queue.busy) return;
    queue.busy = true;
    if (queue.failed && mounted) setState(() => queue.failed = false);
    try {
      while (queue.sending != null || queue.waiting != 0) {
        var change = queue.sending;
        if (change == null) {
          change = queue.sending = _Change(_repo.newClientId(), queue.waiting);
          queue.waiting = 0;
        }
        final saved = await _repo.adjust(id, change.clientId, change.delta);
        queue.sending = null;
        if (mounted) {
          setState(
            () => _items?[id] = saved.withQuantity(
              max(0, saved.quantity + queue.waiting),
            ),
          );
        }
      }
    } on ApiException catch (error) {
      if (error.statusCode >= 500) {
        if (mounted) setState(() => queue.failed = true);
      } else {
        // The server refused for good, so show what is really there.
        queue
          ..sending = null
          ..waiting = 0;
        _toast(describeAuthError(error));
        if (mounted) await refresh();
      }
    } catch (_) {
      // Unknown whether it arrived: keep the key, so sending again is safe.
      if (mounted) setState(() => queue.failed = true);
    } finally {
      queue.busy = false;
    }
  }

  Future<void> _openSheet([StockItem? item]) async {
    final result = await showModalBottomSheet<StockSheetResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      builder: (_) => StockItemSheet(repo: _repo, item: item),
    );
    if (result == null || !mounted) return;
    switch (result) {
      case StockSheetResult.saved:
        break;
      case StockSheetResult.deleted:
        _toast('${item!.name} dihapus dari stok.');
      case StockSheetResult.shop:
        await _toList([item!.id]);
        return;
    }
    await refresh();
  }

  Future<void> _toList([List<String>? ids]) async {
    if (_adding) return;
    setState(() => _adding = true);
    try {
      final result = await _repo.toList(itemIds: ids);
      if (!mounted) return;
      setState(() => _show(result.stock));
      final name = result.list?.name ?? 'daftar belanja';
      _toast(switch (result.added.length) {
        0 => 'Sudah ada di daftar belanja.',
        1 => '${result.added.single} masuk $name.',
        final count => '$count barang masuk $name.',
      });
      widget.onListsChanged?.call();
    } catch (error) {
      _toast(describeAuthError(error));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return RefreshIndicator(
      color: AppColors.forest,
      onRefresh: refresh,
      child: ListView(
        key: const PageStorageKey('stock'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          if (items != null)
            ..._content(items)
          else if (_error != null)
            TunasNote(
              mood: TunasMood.puzzled,
              title: 'Stok belum termuat',
              message: describeAuthError(_error!),
              action: 'Coba lagi',
              actionIcon: Icons.refresh_rounded,
              onAction: refresh,
            )
          else
            const TunasNote(
              mood: TunasMood.sleepy,
              title: 'Memuat stok…',
              message: 'Tunas sedang menghitung isi lemari.',
            ),
        ],
      ),
    );
  }

  List<Widget> _content(Map<String, StockItem> items) {
    final toBuy = items.values.where((i) => i.status != StockStatus.ok);
    final unlisted = toBuy.where((i) => i.onList == null).length;
    final target = _shoppingList?.name ?? 'daftar belanja';
    final summary = items.isEmpty
        ? 'Sabun, tisu, dan kebutuhan rumah selain makanan.'
        : toBuy.isEmpty
        ? '${items.length} barang. Semuanya masih cukup.'
        : unlisted == 0
        ? 'Yang perlu dibeli sudah ada di daftar belanja.'
        : '${toBuy.length} dari ${items.length} barang perlu dibeli.';
    return [
      Semantics(liveRegion: true, child: Text(summary, style: metaStyle)),
      const SizedBox(height: 16),
      if (widget.canEdit) ...[
        if (unlisted > 0) ...[
          FilledButton(
            style: wideClayButton,
            onPressed: _adding ? null : _toList,
            child: Text(
              _adding ? 'Menambahkan…' : 'Masukkan $unlisted barang ke $target',
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 10),
        ],
        OutlinedButton.icon(
          style: wideForestOutline,
          onPressed: _openSheet,
          icon: const Icon(Icons.add, size: 20),
          label: const Text('Tambah barang'),
        ),
      ],
      if (items.isEmpty) ...[
        const SizedBox(height: 20),
        TunasNote(
          mood: TunasMood.idle,
          basket: true,
          title: 'Stok masih kosong',
          message: widget.canEdit
              ? 'Catat barang yang ada di lemari. Sabun dan sejenisnya yang dicentang di daftar belanja juga masuk ke sini.'
              : 'Belum ada barang yang dicatat di rumah ini.',
        ),
      ],
      for (final (label, ids) in _sections) ...[
        SectionLabel(label),
        const Divider(height: 1, thickness: 1, color: AppColors.hairline),
        for (final id in ids)
          if (items[id] case final item?)
            StockRow(
              key: ValueKey(id),
              item: item,
              failed: _queues[id]?.failed ?? false,
              onOpen: widget.canEdit ? () => _openSheet(item) : null,
              onUse: widget.canEdit ? () => _tap(item, -1) : null,
              onAdd: widget.canEdit ? () => _tap(item, 1) : null,
              onRetry: () => _send(id, _queues[id]!),
            ),
      ],
      // Last, so the rows used every day start high on a small phone.
      if (widget.canEdit) ...[
        const SizedBox(height: 24),
        ScanReceiptEntry(
          auth: widget.auth,
          onSaved: () {
            refresh();
            widget.onReceiptSaved?.call();
          },
        ),
      ],
    ];
  }
}

class StockRow extends StatelessWidget {
  const StockRow({
    super.key,
    required this.item,
    this.failed = false,
    this.onOpen,
    this.onUse,
    this.onAdd,
    this.onRetry,
  });
  final StockItem item;
  final bool failed;
  final VoidCallback? onOpen;
  final VoidCallback? onUse;
  final VoidCallback? onAdd;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(border: hairlineBorder),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final details = _details();
        final stepper = _Stepper(item: item, onUse: onUse, onAdd: onAdd);
        // Below this the name would wrap to a word per line beside the buttons.
        final stacked = constraints.maxWidth < 330 * scale;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stacked) ...[
              _Open(onTap: onOpen, name: item.name, child: details),
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: stepper,
                ),
              ),
            ] else
              Row(
                children: [
                  Expanded(
                    child: _Open(
                      onTap: onOpen,
                      name: item.name,
                      child: details,
                    ),
                  ),
                  const SizedBox(width: 8),
                  stepper,
                ],
              ),
            if (failed)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                children: [
                  const Text(
                    'Jumlah belum tersimpan.',
                    style: TextStyle(
                      color: AppColors.deepClay,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextButton(
                    style: textAction(),
                    onPressed: onRetry,
                    child: const Text('Kirim lagi'),
                  ),
                ],
              ),
          ],
        );
      },
    ),
  );

  Widget _details() {
    final status = switch (item.status) {
      StockStatus.out => ('Habis', AppColors.deepClay),
      StockStatus.low => ('Menipis', AppColors.ink),
      StockStatus.ok => null,
    };
    final meta = [
      if (item.onList != null) 'Ada di ${item.onList!.name}',
      ?item.note,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(item.name, style: serif(17)),
        if (status != null) ...[
          const SizedBox(height: 2),
          Text(
            status.$1,
            style: TextStyle(
              color: status.$2,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(meta, style: metaStyle),
        ],
      ],
    );
  }
}

class _Open extends StatelessWidget {
  const _Open({required this.onTap, required this.name, required this.child});
  final VoidCallback? onTap;
  final String name;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onTap != null,
    hint: onTap == null ? null : 'Ubah $name',
    child: InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            heightFactor: 1,
            child: child,
          ),
        ),
      ),
    ),
  );
}

class _Stepper extends StatelessWidget {
  const _Stepper({required this.item, this.onUse, this.onAdd});
  final StockItem item;
  final VoidCallback? onUse;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (onUse != null)
        _StepButton(
          icon: Icons.remove_rounded,
          label: 'Pakai satu ${item.name}',
          onTap: item.quantity > 0 ? onUse : null,
        ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 60),
        child: Semantics(
          container: true,
          liveRegion: true,
          label: item.amount,
          child: ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    formatQuantity(item.quantity),
                    style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 18,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    item.unit,
                    style: const TextStyle(
                      color: AppColors.mutedInk,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      if (onAdd != null)
        _StepButton(
          icon: Icons.add_rounded,
          label: 'Tambah satu ${item.name}',
          onTap: onAdd,
        ),
    ],
  );
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: label,
    onPressed: onTap,
    icon: Icon(icon, size: 22),
    style: IconButton.styleFrom(
      minimumSize: const Size(48, 48),
      foregroundColor: AppColors.forest,
      disabledForegroundColor: AppColors.quietInk,
      side: BorderSide(
        color: onTap == null ? AppColors.hairline : AppColors.moss,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
