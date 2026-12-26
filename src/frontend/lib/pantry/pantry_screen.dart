import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../main.dart' show AppColors, describeAuthError;
import '../receipts/receipt_entry.dart';
import '../stock/stock_repository.dart';
import '../tunas/tunas.dart';
import 'cookbook.dart';
import 'pantry_repository.dart';
import 'recipe_ideas_screen.dart';

String ageLabel(int days) => switch (days) {
  0 => 'hari ini',
  1 => 'kemarin',
  _ => '$days hari lalu',
};

/// A status word only when the date says so; nothing is guessed from age.
(String, Color)? useByStatus(PantryItem item, [DateTime? now]) {
  final useBy = item.useBy;
  if (useBy == null) return null;
  final days = daysBetween(now ?? today(), useBy);
  if (days < 0) return ('Lewat tanggal', AppColors.deepClay);
  if (days <= 1) return ('Habiskan segera', AppColors.ink);
  return null;
}

/// Dapur: what is in the fridge, freezer, and on the shelf, and since when.
class PantryScreen extends StatefulWidget {
  const PantryScreen({
    super.key,
    required this.auth,
    required this.canEdit,
    this.onReceiptSaved,
  });
  final AuthRepository auth;
  final bool canEdit;
  final VoidCallback? onReceiptSaved;

  @override
  State<PantryScreen> createState() => PantryScreenState();
}

class PantryScreenState extends State<PantryScreen> {
  late final PantryRepository _repo = PantryRepository(widget.auth);
  List<PantryItem>? _items;
  Object? _error;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final items = await _repo.items();
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _add() async {
    final clientId = _repo.newClientId();
    final edit = await _openSheet(null);
    if (edit == null) return;
    try {
      await _repo.add(
        clientId: clientId,
        name: edit.name,
        quantity: edit.quantity,
        storage: edit.storage,
        storedOn: edit.storedOn,
        useBy: edit.useBy,
        note: edit.note,
      );
      await refresh();
    } catch (error) {
      _toast(describeAuthError(error));
    }
  }

  Future<void> _edit(PantryItem item) async {
    final edit = await _openSheet(item);
    if (edit == null) return;
    try {
      if (edit.delete) {
        await _repo.delete(item.id);
        _toast('${item.name} sudah habis, dihapus dari dapur.');
      } else if (edit.moveToStock) {
        await StockRepository(widget.auth).moveFromPantry(item.id);
        _toast('${item.name} pindah ke Stok.');
      } else {
        await _repo.update(item.id, {
          'name': edit.name,
          'quantity': edit.quantity,
          'storage': edit.storage,
          'stored_on': isoDate(edit.storedOn),
          'use_by': edit.useBy == null ? null : isoDate(edit.useBy!),
          'note': edit.note,
        });
      }
      await refresh();
    } catch (error) {
      _toast(describeAuthError(error));
      await refresh();
    }
  }

  Future<PantryEdit?> _openSheet(PantryItem? item) =>
      showModalBottomSheet<PantryEdit>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.white,
        builder: (_) => PantryItemSheet(item: item),
      );

  Future<void> _ideas() async {
    await Navigator.of(context).push<void>(
      cookbookRoute(
        context,
        RecipeIdeasScreen(repo: _repo, canEdit: widget.canEdit),
      ),
    );
    if (mounted) await refresh();
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final children = <Widget>[];
    if (items == null && _error != null) {
      children.add(
        TunasNote(
          mood: TunasMood.puzzled,
          title: 'Dapur belum termuat',
          message: describeAuthError(_error!),
          action: 'Coba lagi',
          actionIcon: Icons.refresh_rounded,
          onAction: refresh,
        ),
      );
    } else if (items == null) {
      children.add(
        const TunasNote(
          mood: TunasMood.sleepy,
          title: 'Memuat dapur…',
          message: 'Tunas sedang melihat isi kulkas dan rak.',
        ),
      );
    } else {
      children.addAll(_content(items));
    }
    return RefreshIndicator(
      color: AppColors.forest,
      onRefresh: refresh,
      child: ListView(
        key: const PageStorageKey('pantry'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: children,
      ),
    );
  }

  List<Widget> _content(List<PantryItem> items) {
    final now = today();
    final oldest = items.isEmpty
        ? null
        : items.reduce((a, b) => b.storedOn.isBefore(a.storedOn) ? b : a);
    final summary = oldest == null
        ? 'Belum ada bahan tercatat.'
        : '${items.length} bahan. Paling lama: ${oldest.name}, disimpan ${ageLabel(oldest.ageDays(now))}.';
    int count(String key) => items.where((i) => i.storage == key).length;
    return [
      Text(summary, style: metaStyle),
      const SizedBox(height: 16),
      FactsRow([
        Fact(Icons.kitchen_outlined, 'Kulkas', '${count('fridge')}'),
        Fact(Icons.ac_unit_outlined, 'Freezer', '${count('freezer')}'),
        Fact(Icons.inventory_2_outlined, 'Rak', '${count('shelf')}'),
      ]),
      const SizedBox(height: 18),
      FilledButton(
        style: wideClayButton,
        onPressed: items.isEmpty ? null : _ideas,
        child: const Text('Cari ide masak'),
      ),
      if (widget.canEdit) ...[
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: wideForestOutline,
          onPressed: _add,
          icon: const Icon(Icons.add, size: 20),
          label: const Text('Tambah bahan'),
        ),
      ],
      if (items.isEmpty) ...[
        const SizedBox(height: 8),
        const Text(
          'Ide masak dibuat dari isi dapur, jadi tambahkan bahan dulu.',
          style: metaStyle,
        ),
      ],
      if (widget.canEdit) ...[
        const SizedBox(height: 14),
        ScanReceiptEntry(
          auth: widget.auth,
          onSaved: () {
            refresh();
            widget.onReceiptSaved?.call();
          },
        ),
      ],
      if (items.isEmpty) ...[
        const SizedBox(height: 20),
        TunasNote(
          mood: TunasMood.idle,
          basket: true,
          title: 'Dapur masih kosong',
          message: widget.canEdit
              ? 'Tambahkan bahan yang ada di rumah, atau centang belanjaan agar otomatis masuk Dapur.'
              : 'Belum ada bahan yang dicatat di rumah ini.',
        ),
      ] else
        for (final storage in PantryStorage.all)
          if (count(storage.key) > 0) ...[
            SectionLabel(storage.label),
            const Divider(height: 1, thickness: 1, color: AppColors.hairline),
            for (final item in items.where((i) => i.storage == storage.key))
              _PantryRow(
                item: item,
                now: now,
                onTap: widget.canEdit ? () => _edit(item) : null,
              ),
          ],
    ];
  }
}

class _PantryRow extends StatelessWidget {
  const _PantryRow({required this.item, required this.now, this.onTap});
  final PantryItem item;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final status = useByStatus(item, now);
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        decoration: const BoxDecoration(border: hairlineBorder),
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, style: serif(17)),
                  if (item.quantity != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.quantity!,
                      style: const TextStyle(
                        color: AppColors.ink,
                        fontSize: 14,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    'Disimpan ${ageLabel(item.ageDays(now))} (${shortDate(item.storedOn)})',
                    style: metaStyle,
                  ),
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
                ],
              ),
            ),
            if (onTap != null)
              const Icon(Icons.chevron_right_rounded, color: AppColors.moss),
          ],
        ),
      ),
    );
  }
}

class PantryEdit {
  const PantryEdit({
    this.name = '',
    this.quantity,
    this.storage = 'fridge',
    required this.storedOn,
    this.useBy,
    this.note,
    this.delete = false,
    this.moveToStock = false,
  });
  final String name;
  final String? quantity;
  final String storage;
  final DateTime storedOn;
  final DateTime? useBy;
  final String? note;
  final bool delete;

  /// It turned out to be a household good, not food.
  final bool moveToStock;
}

/// Add or edit one pantry item. With an existing item it also offers
/// "Sudah habis", which removes it.
class PantryItemSheet extends StatefulWidget {
  const PantryItemSheet({super.key, this.item});
  final PantryItem? item;

  @override
  State<PantryItemSheet> createState() => _PantryItemSheetState();
}

class _PantryItemSheetState extends State<PantryItemSheet> {
  late final _name = TextEditingController(text: widget.item?.name);
  late final _quantity = TextEditingController(text: widget.item?.quantity);
  late final _note = TextEditingController(text: widget.item?.note);
  late String _storage = widget.item?.storage ?? 'fridge';
  late DateTime _storedOn = widget.item?.storedOn ?? today();
  late DateTime? _useBy = widget.item?.useBy;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _quantity.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _optional(TextEditingController c) =>
      c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _pickStored() async {
    final picked = await showDatePicker(
      context: context,
      helpText: 'Tanggal disimpan',
      initialDate: _storedOn.isAfter(today()) ? today() : _storedOn,
      firstDate: DateTime(2000),
      lastDate: today(),
    );
    if (picked != null) setState(() => _storedOn = picked);
  }

  Future<void> _pickUseBy() async {
    final picked = await showDatePicker(
      context: context,
      helpText: 'Pakai sebelum',
      initialDate: _useBy ?? today(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _useBy = picked);
  }

  void _save() {
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) {
      setState(() => _error = 'Nama bahan wajib diisi.');
      return;
    }
    Navigator.pop(
      context,
      PantryEdit(
        name: name,
        quantity: _optional(_quantity),
        storage: _storage,
        storedOn: _storedOn,
        useBy: _useBy,
        note: _optional(_note),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      22,
      24,
      22,
      MediaQuery.of(context).viewInsets.bottom + 24,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.item == null ? 'Tambah bahan' : 'Ubah bahan',
          style: serif(22),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          autofocus: widget.item == null,
          maxLength: 120,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: 'Bahan',
            hintText: 'Bayam',
            errorText: _error,
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _quantity,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: 'Jumlah (opsional)',
            hintText: '1 ikat',
          ),
        ),
        const SizedBox(height: 8),
        const Text('Disimpan di', style: labelStyle),
        const SizedBox(height: 6),
        StorageChoice(
          value: _storage,
          onChanged: (value) => setState(() => _storage = value),
        ),
        const SizedBox(height: 12),
        _DateRow(
          label: 'Tanggal disimpan',
          value: shortDate(_storedOn),
          onTap: _pickStored,
        ),
        _DateRow(
          label: 'Pakai sebelum (opsional)',
          value: _useBy == null ? 'Belum diisi' : shortDate(_useBy!),
          onTap: _pickUseBy,
          onClear: _useBy == null ? null : () => setState(() => _useBy = null),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _note,
          maxLength: 240,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Catatan (opsional)',
            hintText: 'Sisa setengah, wadah biru',
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            if (widget.item != null)
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.deepClay,
                ),
                onPressed: () => Navigator.pop(
                  context,
                  PantryEdit(storedOn: _storedOn, delete: true),
                ),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Sudah habis'),
              ),
            FilledButton(
              onPressed: _save,
              child: Text(widget.item == null ? 'Simpan bahan' : 'Simpan'),
            ),
          ],
        ),
        if (widget.item != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: textAction(),
              onPressed: () => Navigator.pop(
                context,
                PantryEdit(storedOn: _storedOn, moveToStock: true),
              ),
              icon: const Icon(Icons.shelves),
              label: const Text('Bukan makanan, pindahkan ke Stok'),
            ),
          ),
      ],
    ),
  );
}

class _DateRow extends StatelessWidget {
  const _DateRow({
    required this.label,
    required this.value,
    required this.onTap,
    this.onClear,
  });
  final String label;
  final String value;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(border: hairlineBorder),
    child: Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.event_outlined,
                      color: AppColors.moss,
                      size: 22,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(label, style: metaStyle),
                          Text(
                            value,
                            style: const TextStyle(
                              color: AppColors.ink,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (onClear != null)
          IconButton(
            tooltip: 'Hapus tanggal pakai sebelum',
            onPressed: onClear,
            color: AppColors.mutedInk,
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    ),
  );
}
