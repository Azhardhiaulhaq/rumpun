import 'package:flutter/material.dart';

import '../api/models.dart';
import '../main.dart' show AppColors, describeAuthError;
import '../pantry/cookbook.dart';
import 'stock_repository.dart';

enum StockSheetResult { saved, deleted, shop }

/// Add or edit one household good. It saves itself, so a failed save keeps
/// what was typed.
class StockItemSheet extends StatefulWidget {
  const StockItemSheet({super.key, required this.repo, this.item});
  final StockRepository repo;
  final StockItem? item;

  @override
  State<StockItemSheet> createState() => _StockItemSheetState();
}

class _StockItemSheetState extends State<StockItemSheet> {
  late final _name = TextEditingController(text: widget.item?.name);
  late final _quantity = TextEditingController(
    text: formatQuantity(widget.item?.quantity ?? 1),
  );
  late final _minimum = TextEditingController(
    text: formatQuantity(widget.item?.minQuantity ?? 0),
  );
  late final _note = TextEditingController(text: widget.item?.note);
  late String? _group = widget.item?.group;
  late String _unit = widget.item?.unit ?? 'pcs';

  /// The count this edit replaces; the server refuses if it has moved on.
  late double? _expected = widget.item?.quantity;
  late final _clientId = widget.repo.newClientId();
  bool _minimumTouched = false;
  bool _busy = false;
  String? _nameError;
  String? _quantityError;
  String? _minimumError;
  String? _error;

  bool get _isNew => widget.item == null;

  @override
  void dispose() {
    for (final controller in [_name, _quantity, _minimum, _note]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _quantityChanged(String text) {
    // Mirrors the server default: warn at the last one when several are kept.
    if (!_isNew || _minimumTouched) return;
    _minimum.text = (parseQuantityInput(text) ?? 0) > 1 ? '1' : '0';
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final quantity = parseQuantityInput(_quantity.text);
    final minimum = parseQuantityInput(_minimum.text);
    setState(() {
      _nameError = name.isEmpty ? 'Nama barang wajib diisi.' : null;
      _quantityError = quantity == null ? 'Isi dengan angka.' : null;
      _minimumError = minimum == null ? 'Isi dengan angka.' : null;
      _error = null;
    });
    if (name.isEmpty || quantity == null || minimum == null || _busy) return;
    final note = _note.text.trim();
    final fields = <String, dynamic>{
      'name': name,
      'group': ?_group,
      'unit': _unit,
      'min_quantity': minimum,
      'note': note.isEmpty ? null : note,
    };
    setState(() => _busy = true);
    try {
      final item = widget.item;
      if (item == null) {
        await widget.repo.add(_clientId, {...fields, 'quantity': quantity});
      } else {
        await widget.repo.edit(item.id, {
          ...fields,
          if (quantity != item.quantity) ...{
            'quantity': quantity,
            'expected_quantity': _expected,
          },
        });
      }
      if (mounted) Navigator.pop(context, StockSheetResult.saved);
    } on ApiException catch (error) {
      if (error.code == 'stock_conflict') {
        await _explainConflict();
      } else if (error.code == 'stock_name_taken') {
        _fail(nameError: error.message);
      } else {
        _fail(error: describeAuthError(error));
      }
    } catch (error) {
      _fail(error: describeAuthError(error));
    }
  }

  void _fail({String? nameError, String? error}) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _nameError = nameError;
      _error = error;
    });
  }

  Future<void> _explainConflict() async {
    try {
      final stock = await widget.repo.stock();
      final current = stock.items
          .where((item) => item.id == widget.item!.id)
          .firstOrNull;
      if (current == null) {
        _fail(error: 'Barang ini baru saja dihapus anggota lain.');
        return;
      }
      _expected = current.quantity;
      _fail(
        error:
            'Anggota lain baru mengubah jumlahnya jadi ${current.amount}. Periksa angkanya, lalu simpan lagi.',
      );
    } catch (error) {
      _fail(error: describeAuthError(error));
    }
  }

  Future<void> _delete() async {
    final item = widget.item!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Hapus ${item.name}?'),
        content: const Text(
          'Barang ini tidak dihitung lagi untuk semua anggota rumah. Kalau hanya habis, cukup ubah jumlahnya jadi 0.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.deepClay),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Hapus barang'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.repo.delete(item.id);
      if (mounted) Navigator.pop(context, StockSheetResult.deleted);
    } catch (error) {
      _fail(error: describeAuthError(error));
    }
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
        Semantics(
          header: true,
          child: Text(
            _isNew ? 'Tambah barang' : 'Ubah barang',
            style: serif(22),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          autofocus: _isNew,
          maxLength: 120,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: 'Barang',
            hintText: 'Sabun mandi',
            errorText: _nameError,
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _quantity,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: _quantityChanged,
                decoration: InputDecoration(
                  labelText: 'Jumlah',
                  errorText: _quantityError,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: UnitField(
                value: _unit,
                onChanged: (value) => setState(() => _unit = value),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _minimum,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => _minimumTouched = true,
          decoration: InputDecoration(
            labelText: 'Ingatkan saat sisa',
            helperText: 'Isi 0 kalau cukup diingatkan saat habis.',
            helperMaxLines: 3,
            errorText: _minimumError,
          ),
        ),
        const SizedBox(height: 16),
        const Text('Kelompok', style: labelStyle),
        const SizedBox(height: 6),
        GroupChoice(
          value: _group,
          onChanged: (value) => setState(() => _group = value),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _note,
          maxLength: 240,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Catatan (opsional)',
            hintText: 'Merek, ukuran, atau tempat simpan',
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 4),
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: const TextStyle(
                color: AppColors.deepClay,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton(
          style: sheetButton,
          onPressed: _busy ? null : _save,
          child: Text(
            _busy
                ? 'Menyimpan…'
                : _isNew
                ? 'Simpan barang'
                : 'Simpan',
          ),
        ),
        if (widget.item case final item?) ...[
          const SizedBox(height: 8),
          if (item.onList == null)
            TextButton.icon(
              style: textAction(),
              onPressed: _busy
                  ? null
                  : () => Navigator.pop(context, StockSheetResult.shop),
              icon: const Icon(Icons.playlist_add_rounded),
              label: const Text('Masukkan ke daftar belanja'),
            ),
          TextButton.icon(
            style: textAction(AppColors.deepClay),
            onPressed: _busy ? null : _delete,
            icon: const Icon(Icons.delete_outline),
            label: const Text('Hapus dari stok'),
          ),
        ],
      ],
    ),
  );
}

/// The usual units, plus whatever unit the item already has.
class UnitField extends StatelessWidget {
  const UnitField({super.key, required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
    initialValue: value,
    isExpanded: true,
    decoration: const InputDecoration(labelText: 'Satuan'),
    items: [
      for (final unit in {...stockUnits, value})
        DropdownMenuItem(
          value: unit,
          child: Text(unit, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: onChanged == null ? null : (unit) => onChanged!(unit!),
  );
}

class GroupChoice extends StatelessWidget {
  const GroupChoice({super.key, required this.value, required this.onChanged});

  /// Null lets the server choose from the name.
  final String? value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final group in StockGroup.all)
        ChoiceChip(
          materialTapTargetSize: MaterialTapTargetSize.padded,
          showCheckmark: false,
          label: Text(group.label),
          selected: value == group.key,
          selectedColor: AppColors.paleMoss,
          backgroundColor: Colors.white,
          side: BorderSide(
            color: value == group.key ? AppColors.forest : AppColors.hairline,
          ),
          labelStyle: const TextStyle(
            color: AppColors.ink,
            fontWeight: FontWeight.w600,
          ),
          onSelected: (_) => onChanged(group.key),
        ),
    ],
  );
}
