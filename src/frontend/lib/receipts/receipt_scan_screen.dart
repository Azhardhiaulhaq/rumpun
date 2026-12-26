import 'dart:math';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../finance/quick_record_sheet.dart';
import '../main.dart' show AppColors, describeAuthError;
import '../pantry/cookbook.dart';
import '../stock/stock_repository.dart';
import '../tunas/tunas.dart';
import 'receipt_entry.dart';
import 'receipt_repository.dart';
import 'receipt_review.dart';

/// Photos of one receipt, a review of what was read, then one save.
class ReceiptScanScreen extends StatefulWidget {
  const ReceiptScanScreen({super.key, required this.auth});
  final AuthRepository auth;

  /// Tests replace the camera and gallery here.
  @visibleForTesting
  static ReceiptPhotoSource photoSource = pickReceiptPhotos;

  @override
  State<ReceiptScanScreen> createState() => _ReceiptScanScreenState();
}

class _ReceiptScanScreenState extends State<ReceiptScanScreen> {
  late final _repo = ReceiptRepository(widget.auth);
  final _photos = <ReceiptPhoto>[];
  ParsedGroceryReceipt? _receipt;
  String _saveKey = '';
  List<StockItem> _stock = const [];

  // Going back while reading abandons that answer but keeps the photos.
  int _reading = 0;
  bool _busy = false;
  Object? _error;

  SavedReceipt? _saved;
  bool _savedEarlier = false;
  bool _expenseRecorded = false;

  bool get _done => _saved != null || _savedEarlier;

  Future<void> _addPhotos(ImageSource source) async {
    try {
      final photos = await ReceiptScanScreen.photoSource(
        source,
        maxReceiptPhotos - _photos.length,
      );
      if (!mounted || photos.isEmpty) return;
      setState(() {
        _photos.addAll(photos.take(maxReceiptPhotos - _photos.length));
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _read() async {
    final attempt = ++_reading;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // The names already in Stok only help matching; reading works without them.
      final stock = StockRepository(widget.auth)
          .stock()
          .then((stock) => stock.items)
          .catchError((Object _) => const <StockItem>[]);
      final receipt = await _repo.read(List.of(_photos));
      final items = await stock;
      if (!mounted || attempt != _reading) return;
      setState(() {
        _busy = false;
        _receipt = receipt;
        _stock = items;
        _saveKey = _repo.newClientId();
      });
    } catch (error) {
      if (!mounted || attempt != _reading) return;
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  void _stopReading() => setState(() {
    _reading++;
    _busy = false;
  });

  /// Returns why it failed, or null once the receipt is saved.
  Future<String?> _save(List<ReceiptLine> lines) async {
    try {
      final saved = await _repo.save(_saveKey, _receipt!, lines);
      if (mounted) setState(() => _saved = saved);
      return null;
    } on ApiException catch (error) {
      if (error.code == 'receipt_already_saved') {
        if (mounted) setState(() => _savedEarlier = true);
        return null;
      }
      return error.message;
    } catch (error) {
      return '${describeAuthError(error)} Aman dicoba lagi, barang tidak akan tercatat dua kali.';
    }
  }

  Future<void> _recordExpense() async {
    final receipt = _receipt!;
    final recorded = await showQuickRecordSheet(
      context,
      widget.auth,
      initialAmountAtomic: receipt.total,
      initialDescription: receipt.store ?? 'Belanja',
      initialDate: receipt.purchasedOn,
    );
    if (recorded && mounted) setState(() => _expenseRecorded = true);
  }

  Future<void> _leave() async {
    if (_busy) {
      _stopReading();
      return;
    }
    if (_receipt != null && !_done) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Belum disimpan'),
          content: const Text(
            'Hasil baca struk dan perubahanmu akan hilang kalau keluar sekarang.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Lanjut periksa'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.deepClay),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Buang hasilnya'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    _close();
  }

  void _close() => Navigator.pop<GroceryScanResult>(context, (
    saved: _done,
    expenseRecorded: _expenseRecorded,
  ));

  @override
  Widget build(BuildContext context) => PopScope<GroceryScanResult>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _leave();
    },
    child: Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: AppColors.ink,
        leading: IconButton(
          tooltip: _busy ? 'Berhenti membaca' : 'Kembali',
          onPressed: _leave,
          icon: const Icon(Icons.arrow_back_rounded),
        ),
      ),
      body: SafeArea(
        top: false,
        child: switch (_receipt) {
          _ when _done => _doneView(),
          _ when _busy => _readingView(),
          final receipt? => ReceiptReview(
            receipt: receipt,
            stock: _stock,
            onSave: _save,
          ),
          _ => _photosView(),
        },
      ),
    ),
  );

  Widget _page(List<Widget> children) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
    children: children,
  );

  Widget _readingView() => _page([
    const TunasNote(
      mood: TunasMood.sleepy,
      title: 'Membaca struk…',
      message:
          'Struk panjang bisa butuh satu menit lebih. Jangan tutup layar ini dulu.',
    ),
    const SizedBox(height: 16),
    const LinearProgressIndicator(
      minHeight: 3,
      color: AppColors.moss,
      backgroundColor: AppColors.hairline,
      semanticsLabel: 'Membaca struk',
    ),
    const SizedBox(height: 16),
    Center(
      child: TextButton(
        style: textAction(),
        onPressed: _stopReading,
        child: const Text('Berhenti membaca'),
      ),
    ),
  ]);

  Widget _photosView() {
    final full = _photos.length >= maxReceiptPhotos;
    final error = _error == null ? null : describeScanError(_error!);
    return _page([
      Semantics(
        header: true,
        child: Text('Pindai struk belanja', style: serif(26)),
      ),
      const SizedBox(height: 8),
      const Text(
        'Struk toko mana pun bisa, termasuk nota tulisan tangan dan tangkapan layar pesanan. Struk panjang boleh difoto per bagian, urut dari atas.',
        style: TextStyle(color: AppColors.mutedInk, height: 1.5),
      ),
      if (error != null) ...[
        const SizedBox(height: 16),
        ReceiptNotice(title: error.$1, message: error.$2, alert: true),
      ],
      const SizedBox(height: 20),
      if (_photos.isNotEmpty) ...[
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final (index, photo) in _photos.indexed)
              _PhotoTile(
                photo: photo,
                number: index + 1,
                onRemove: () => setState(() {
                  _photos.removeAt(index);
                  _error = null;
                }),
              ),
          ],
        ),
        const SizedBox(height: 20),
        FilledButton(
          style: wideClayButton,
          onPressed: _read,
          child: Text(
            error == null || _error is PhotoProblem
                ? 'Baca struk'
                : 'Baca lagi',
          ),
        ),
        const SizedBox(height: 10),
      ],
      if (!full) ...[
        if (_photos.isEmpty)
          FilledButton.icon(
            style: wideClayButton,
            onPressed: () => _addPhotos(ImageSource.camera),
            icon: const Icon(Icons.photo_camera_outlined, size: 20),
            label: const Text('Foto struk'),
          )
        else
          OutlinedButton.icon(
            style: wideForestOutline,
            onPressed: () => _addPhotos(ImageSource.camera),
            icon: const Icon(Icons.photo_camera_outlined, size: 20),
            label: const Text('Foto bagian berikutnya'),
          ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: wideForestOutline,
          onPressed: () => _addPhotos(ImageSource.gallery),
          icon: const Icon(Icons.photo_library_outlined, size: 20),
          label: const Text('Pilih dari galeri'),
        ),
        const SizedBox(height: 16),
      ],
      Text(
        full
            ? 'Sudah $maxReceiptPhotos foto, batas untuk satu struk.'
            : 'Paling banyak $maxReceiptPhotos foto untuk satu struk.',
        style: metaStyle,
      ),
      const SizedBox(height: 6),
      const Text(
        'Foto dikirim ke layanan AI untuk dibaca dan tidak disimpan di server Rumpun. Tidak ada yang tercatat sebelum kamu periksa.',
        style: metaStyle,
      ),
    ]);
  }

  Widget _doneView() {
    final saved = _saved;
    final receipt = _receipt!;
    final where = saved == null
        ? 'Struk ini sudah tersimpan di percobaan sebelumnya, jadi perubahan terakhirmu tidak ikut. Periksa hasilnya di Dapur dan Stok.'
        : [
            if (saved.pantryCount > 0) '${saved.pantryCount} bahan masuk Dapur',
            if (saved.stockCount > 0) '${saved.stockCount} barang masuk Stok',
          ].join(' dan ');
    final detail = [
      if (receipt.total != null) 'Total ${rupiah(receipt.total!)}',
      ?receipt.store,
      if (receipt.purchasedOn != null) shortDate(receipt.purchasedOn!),
    ].join(', ');
    return _page([
      TunasNote(
        mood: TunasMood.wave,
        title: 'Belanjaan tersimpan',
        message: saved == null ? where : '$where.',
      ),
      if (saved != null && saved.stock.isNotEmpty) ...[
        const SectionLabel('Stok sekarang'),
        const Divider(height: 1, thickness: 1, color: AppColors.hairline),
        for (final item in saved.stock)
          Container(
            decoration: const BoxDecoration(border: hairlineBorder),
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, style: serif(16)),
                const SizedBox(height: 2),
                Text(
                  'Tambah ${formatQuantity(item.added)}, sekarang ${formatQuantity(item.quantity)} ${item.unit}',
                  style: metaStyle,
                ),
              ],
            ),
          ),
      ],
      const SizedBox(height: 24),
      if (_expenseRecorded) ...[
        const ReceiptNotice(
          title: 'Pengeluaran sudah dicatat',
          message: 'Lihat di Keuangan, bagian Riwayat.',
        ),
        const SizedBox(height: 16),
        FilledButton(
          style: wideClayButton,
          onPressed: _close,
          child: const Text('Selesai'),
        ),
      ] else ...[
        Text('Catat pengeluarannya juga?', style: serif(19)),
        const SizedBox(height: 4),
        Text(
          detail.isEmpty
              ? 'Totalnya tidak terbaca, jadi jumlahnya kamu isi sendiri.'
              : '$detail. Kamu pilih akun dan kategorinya dulu.',
          style: metaStyle,
        ),
        const SizedBox(height: 14),
        FilledButton(
          style: wideClayButton,
          onPressed: _recordExpense,
          child: const Text('Catat pengeluaran'),
        ),
        const SizedBox(height: 10),
        OutlinedButton(
          style: wideForestOutline,
          onPressed: _close,
          child: const Text('Selesai tanpa mencatat'),
        ),
      ],
    ]);
  }
}

class _PhotoTile extends StatelessWidget {
  const _PhotoTile({
    required this.photo,
    required this.number,
    required this.onRemove,
  });
  final ReceiptPhoto photo;
  final int number;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return SizedBox(
      width: 120 * min(scale, 1.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            image: true,
            label: 'Foto struk bagian $number',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                height: 150,
                color: AppColors.paper,
                child: Image.memory(
                  photo.bytes,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  cacheWidth: 360,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => const Icon(
                    Icons.receipt_long_outlined,
                    color: AppColors.moss,
                    size: 36,
                  ),
                ),
              ),
            ),
          ),
          TextButton(
            style: textAction(
              AppColors.deepClay,
            ).copyWith(padding: const WidgetStatePropertyAll(EdgeInsets.zero)),
            onPressed: onRemove,
            child: Text('Hapus foto $number'),
          ),
        ],
      ),
    );
  }
}
