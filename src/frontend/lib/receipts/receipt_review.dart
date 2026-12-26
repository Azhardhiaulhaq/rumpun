import 'package:flutter/material.dart';

import '../api/models.dart';
import '../main.dart' show AppColors;
import '../pantry/cookbook.dart';
import '../stock/stock_repository.dart';
import 'receipt_line_sheet.dart';
import 'receipt_repository.dart';

/// "Rp 12.500" that never breaks between the sign and the number.
String rupiah(int atomic) => Money(
  atomic: atomic.abs(),
  currency: 'IDR',
  minorUnit: 0,
).format().replaceAll(' ', '\u00A0');

/// Everything read from the receipt, doubtful lines first, with one save.
class ReceiptReview extends StatefulWidget {
  const ReceiptReview({
    super.key,
    required this.receipt,
    required this.stock,
    required this.onSave,
  });
  final ParsedGroceryReceipt receipt;
  final List<StockItem> stock;

  /// Returns why saving failed, or null when it worked.
  final Future<String?> Function(List<ReceiptLine> lines) onSave;

  @override
  State<ReceiptReview> createState() => _ReceiptReviewState();
}

const _checkSection = 'check';

/// A line plus where it is shown. The section only changes after an edit, so
/// skipping one row never slides another one under the same finger.
class _Entry {
  _Entry(this.line)
    : section = line.doubtful || line.unfinished
          ? _checkSection
          : line.destination.key;
  ReceiptLine line;
  String section;

  /// Where a skipped line goes when it is taken back.
  ReceiptDestination? before;
}

class _ReceiptReviewState extends State<ReceiptReview> {
  late final _entries = [for (final line in widget.receipt.lines) _Entry(line)];
  bool _saving = false;
  String? _error;

  Iterable<_Entry> get _kept => _entries.where((entry) => entry.line.kept);

  /// What the matched item will hold after this line and the ones above it.
  double _after(_Entry entry) {
    var total = entry.line.match!.quantity;
    for (final other in _kept) {
      if (other.line.goesToStock &&
          other.line.match?.id == entry.line.match!.id) {
        total += other.line.quantity ?? 0;
      }
      if (identical(other, entry)) break;
    }
    return total;
  }

  Future<void> _edit(_Entry entry) async {
    final edited = await showModalBottomSheet<ReceiptLine>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      builder: (_) => ReceiptLineSheet(line: entry.line, stock: widget.stock),
    );
    if (edited == null || !mounted) return;
    setState(() {
      entry
        ..line = edited
        ..before = null
        ..section = edited.destination.key;
    });
  }

  void _toggle(_Entry entry) {
    if (entry.line.kept) {
      setState(() {
        entry
          ..before = entry.line.destination
          ..line = entry.line.moveTo(ReceiptDestination.skip);
      });
    } else if (entry.before != null) {
      setState(() => entry.line = entry.line.moveTo(entry.before!));
    } else {
      _edit(entry);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave([for (final entry in _kept) entry.line]);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final receipt = widget.receipt;
    final header = [
      if (receipt.purchasedOn != null) shortDate(receipt.purchasedOn!),
      if (receipt.total != null) 'Total ${rupiah(receipt.total!)}',
    ].join(' · ');
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Semantics(
                header: true,
                child: Text(
                  receipt.store ?? 'Toko tidak terbaca',
                  style: serif(26),
                ),
              ),
              if (header.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(header, style: metaStyle),
              ],
              const SizedBox(height: 14),
              ..._notices(receipt),
              for (final (key, label) in [
                (_checkSection, 'Perlu dicek'),
                for (final place in ReceiptDestination.all)
                  (place.key, place.label),
              ])
                ..._section(key, label),
            ],
          ),
        ),
        _saveBar(),
      ],
    );
  }

  List<Widget> _notices(ParsedGroceryReceipt receipt) {
    final difference = (receipt.total ?? 0) - receipt.linesTotal;
    final saved = receipt.savedBefore;
    return [
      if (saved != null)
        ReceiptNotice(
          title: 'Struk ini mungkin sudah disimpan',
          message:
              '${saved.$1 ?? 'Anggota rumah'} menyimpan struk dengan tanggal dan total yang sama pada ${shortDate(saved.$2)}. Simpan lagi hanya kalau ini belanjaan lain.',
          alert: true,
        ),
      if (receipt.incomplete)
        const ReceiptNotice(
          title: 'Mungkin ada baris yang terlewat',
          message: 'Sebagian struk tidak terbaca. Bandingkan dengan aslinya.',
          alert: true,
        ),
      if (receipt.totalStatus == 'mismatch')
        ReceiptNotice(
          title: 'Harga tidak cocok dengan total',
          message:
              'Jumlah semua baris ${rupiah(receipt.linesTotal)}, padahal total struk ${rupiah(receipt.total!)}. ${difference > 0 ? 'Kurang' : 'Lebih'} ${rupiah(difference)}, jadi mungkin ada baris yang terlewat atau salah baca.',
          alert: true,
        )
      else if (receipt.totalStatus == 'match')
        const Text('Harga semua baris cocok dengan total.', style: metaStyle)
      else
        ReceiptNotice(
          title: 'Total belum bisa dicocokkan',
          message: receipt.totalStatus == 'missing_total'
              ? 'Total di struk tidak terbaca. Jumlah semua baris ${rupiah(receipt.linesTotal)}.'
              : 'Ada harga barang yang tidak terbaca.',
        ),
    ].expand((notice) => [notice, const SizedBox(height: 10)]).toList();
  }

  List<Widget> _section(String key, String label) {
    final entries = [
      for (final entry in _entries)
        if (entry.section == key) entry,
    ];
    if (entries.isEmpty) return const [];
    return [
      SectionLabel('$label (${entries.length})'),
      const Divider(height: 1, thickness: 1, color: AppColors.hairline),
      for (final entry in entries)
        _LineRow(
          line: entry.line,
          checking: key == _checkSection,
          showPlace: key != entry.line.destination.key,
          after: entry.line.goesToStock && entry.line.match != null
              ? _after(entry)
              : null,
          onEdit: _saving ? null : () => _edit(entry),
          onToggle: _saving ? null : () => _toggle(entry),
        ),
    ];
  }

  Widget _saveBar() {
    final kept = _kept.toList();
    final goods = kept.where((entry) => entry.line.goesToStock).length;
    final unfinished = kept.where((entry) => entry.line.unfinished).toList();
    final split = [
      if (kept.length > goods) '${kept.length - goods} ke Dapur',
      if (goods > 0) '$goods ke Stok',
    ].join(', ');
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.hairline)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
      // Pinned over the list, so growth is capped to keep rows visible.
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_error != null) ...[
              Semantics(
                liveRegion: true,
                child: Text(
                  'Belum tersimpan. $_error',
                  style: const TextStyle(
                    color: AppColors.deepClay,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            FilledButton(
              style: wideClayButton,
              onPressed: _saving || kept.isEmpty
                  ? null
                  : unfinished.isNotEmpty
                  ? () => _edit(unfinished.first)
                  : _save,
              child: Text(
                _saving
                    ? 'Menyimpan…'
                    : unfinished.isNotEmpty
                    ? 'Lengkapi ${unfinished.length} barang dulu'
                    : 'Simpan ${kept.length} barang',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              kept.isEmpty ? 'Semua baris dilewati.' : split,
              textAlign: TextAlign.center,
              style: metaStyle,
            ),
          ],
        ),
      ),
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({
    required this.line,
    required this.checking,
    required this.showPlace,
    required this.after,
    required this.onEdit,
    required this.onToggle,
  });
  final ReceiptLine line;
  final bool checking;
  final bool showPlace;
  final double? after;
  final VoidCallback? onEdit;
  final VoidCallback? onToggle;

  static const _reasons = {
    'name': 'Nama tidak terbaca',
    'quantity': 'Jumlah tidak terbaca',
    'price': 'Harga tidak terbaca',
    'destination': 'Tempat simpan masih tebakan',
  };

  @override
  Widget build(BuildContext context) {
    final name = line.name.trim();
    final title = name.isNotEmpty
        ? name
        : line.kept
        ? 'Nama belum diisi'
        : line.raw ?? 'Baris tanpa nama';
    final facts = [
      if (line.quantity != null && (line.kept || checking))
        '${formatQuantity(line.quantity!)} ${line.unit}',
      if (line.price != null)
        '${line.price! < 0 ? '-' : ''}${rupiah(line.price!)}',
    ].join(' · ');
    final reasons = [
      for (final MapEntry(:key, :value) in _reasons.entries)
        if (line.unsure.contains(key)) value,
    ];
    if (checking && reasons.isEmpty) reasons.add('Kurang jelas terbaca');
    final match = line.match;
    return Container(
      decoration: const BoxDecoration(border: hairlineBorder),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: onEdit != null,
              child: InkWell(
                onTap: onEdit,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          style: serif(
                            16,
                            color: line.kept
                                ? AppColors.ink
                                : AppColors.mutedInk,
                          ),
                        ),
                        if (facts.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            facts,
                            style: const TextStyle(
                              color: AppColors.ink,
                              fontSize: 14,
                            ),
                          ),
                        ],
                        if (showPlace) ...[
                          const SizedBox(height: 2),
                          Text(
                            line.kept
                                ? 'Ke ${line.destination.label}'
                                : 'Dilewati, tidak disimpan',
                            style: metaStyle,
                          ),
                        ],
                        if (after != null && match != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            'Menambah ${match.name} di Stok, jadi ${formatQuantity(after!)} ${match.unit}',
                            style: metaStyle,
                          ),
                        ],
                        if (checking && line.kept) ...[
                          const SizedBox(height: 2),
                          Text(
                            reasons.join('. '),
                            style: const TextStyle(
                              color: AppColors.deepClay,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (line.raw != null) ...[
                            const SizedBox(height: 2),
                            Text('Di struk: ${line.raw}', style: metaStyle),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: line.kept ? 'Lewati $title' : 'Simpan juga $title',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            color: line.kept ? AppColors.mutedInk : AppColors.forest,
            onPressed: onToggle,
            icon: Icon(line.kept ? Icons.close_rounded : Icons.add_rounded),
          ),
        ],
      ),
    );
  }
}

/// A flat note about the scan; [alert] marks something to act on.
class ReceiptNotice extends StatelessWidget {
  const ReceiptNotice({
    super.key,
    required this.title,
    required this.message,
    this.alert = false,
  });
  final String title;
  final String message;
  final bool alert;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: alert,
    child: Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: alert ? apricot : AppColors.paper,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            alert ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            size: 20,
            color: alert ? AppColors.deepClay : AppColors.forest,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: alert ? AppColors.deepClay : AppColors.forest,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 13.5,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
