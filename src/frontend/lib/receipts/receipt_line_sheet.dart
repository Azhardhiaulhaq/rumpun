import 'package:flutter/material.dart';

import '../main.dart' show AppColors;
import '../pantry/cookbook.dart';
import '../stock/stock_item_sheet.dart' show GroupChoice, UnitField;
import '../stock/stock_repository.dart';
import 'receipt_repository.dart';

/// Correct one receipt line: what it is, how many, and where it goes.
class ReceiptLineSheet extends StatefulWidget {
  const ReceiptLineSheet({super.key, required this.line, required this.stock});
  final ReceiptLine line;
  final List<StockItem> stock;

  @override
  State<ReceiptLineSheet> createState() => _ReceiptLineSheetState();
}

class _ReceiptLineSheetState extends State<ReceiptLineSheet> {
  late final _name = TextEditingController(text: widget.line.name);
  late final _quantity = TextEditingController(
    text: widget.line.quantity == null
        ? ''
        : formatQuantity(widget.line.quantity!),
  );
  late String _unit = widget.line.unit;
  // Taking back a skipped line means choosing a place, so none is preselected.
  late ReceiptDestination? _place = widget.line.kept
      ? widget.line.destination
      : null;
  late String? _group = widget.line.group;
  late StockMatch? _match = widget.line.match;
  String? _nameError;
  String? _quantityError;
  String? _placeError;

  late final _matches = <String, StockMatch>{
    for (final item in widget.stock)
      item.id: StockMatch(
        id: item.id,
        name: item.name,
        quantity: item.quantity,
        unit: item.unit,
      ),
    ?widget.line.match?.id: ?widget.line.match,
  };

  @override
  void dispose() {
    _name.dispose();
    _quantity.dispose();
    super.dispose();
  }

  bool get _toStock => _place == ReceiptDestination.stock;

  void _save() {
    final skipped = _place == ReceiptDestination.skip;
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final typed = _quantity.text.trim();
    final quantity = parseQuantityInput(typed);
    setState(() {
      _nameError = name.isEmpty && !skipped ? 'Nama barang wajib diisi.' : null;
      _quantityError = skipped
          ? null
          : typed.isEmpty
          ? (_toStock ? 'Isi jumlah untuk Stok.' : null)
          : quantity == null || quantity <= 0
          ? 'Isi angka lebih dari 0.'
          : null;
      _placeError = _place == null ? 'Pilih tempat simpannya.' : null;
    });
    if (_nameError != null || _quantityError != null || _placeError != null) {
      return;
    }
    // The server never keeps two items with one name, so show the match now.
    final match =
        _match ??
        _matches.values
            .where((m) => m.name.toLowerCase() == name.toLowerCase())
            .firstOrNull;
    Navigator.pop(
      context,
      ReceiptLine(
        raw: widget.line.raw,
        name: name,
        quantity: quantity == null || quantity <= 0 ? null : quantity,
        unit: _toStock && match != null ? match.unit : _unit,
        price: widget.line.price,
        destination: _place!,
        group: _toStock ? _group ?? 'other' : null,
        match: _toStock ? match : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final match = _toStock ? _match : null;
    return SingleChildScrollView(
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
            child: Text('Periksa barang', style: serif(22)),
          ),
          if (widget.line.raw != null) ...[
            const SizedBox(height: 4),
            Text('Di struk: ${widget.line.raw}', style: metaStyle),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            maxLength: 120,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Barang',
              errorText: _nameError,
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
                  decoration: InputDecoration(
                    labelText: 'Jumlah',
                    errorText: _quantityError,
                    errorMaxLines: 3,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: UnitField(
                  // An existing item keeps counting in its own unit.
                  key: ValueKey(match?.id),
                  value: match?.unit ?? _unit,
                  onChanged: match != null
                      ? null
                      : (value) => setState(() => _unit = value),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Text('Simpan di', style: labelStyle),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final place in ReceiptDestination.all)
                ChoiceChip(
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  showCheckmark: false,
                  label: Text(place.label),
                  selected: _place == place,
                  selectedColor: AppColors.paleMoss,
                  backgroundColor: Colors.white,
                  side: BorderSide(
                    color: _place == place
                        ? AppColors.forest
                        : AppColors.hairline,
                  ),
                  labelStyle: const TextStyle(
                    color: AppColors.ink,
                    fontWeight: FontWeight.w600,
                  ),
                  onSelected: (_) => setState(() {
                    _place = place;
                    _placeError = null;
                  }),
                ),
            ],
          ),
          if (_placeError != null) ...[
            const SizedBox(height: 4),
            Semantics(
              liveRegion: true,
              child: Text(
                _placeError!,
                style: const TextStyle(
                  color: AppColors.deepClay,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
          if (_toStock) ...[
            const SizedBox(height: 16),
            DropdownButtonFormField<String?>(
              initialValue: _match?.id,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Masuk ke'),
              items: [
                const DropdownMenuItem(child: Text('Barang baru di Stok')),
                for (final option in _matches.values)
                  DropdownMenuItem(
                    value: option.id,
                    child: Text(option.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (id) => setState(() => _match = _matches[id]),
            ),
            if (_match == null) ...[
              const SizedBox(height: 16),
              const Text('Kelompok', style: labelStyle),
              const SizedBox(height: 6),
              GroupChoice(
                value: _group,
                onChanged: (value) => setState(() => _group = value),
              ),
            ],
          ],
          const SizedBox(height: 20),
          FilledButton(
            style: sheetButton,
            onPressed: _save,
            child: const Text('Pakai ini'),
          ),
        ],
      ),
    );
  }
}
