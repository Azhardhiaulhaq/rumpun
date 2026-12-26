import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

import '../api/auth_repository.dart';
import '../api/models.dart';
import '../main.dart' show describeAuthError;
import '../pantry/pantry_repository.dart' show isoDate;

/// One part of a receipt, already shrunk, kept in memory until it is saved.
class ReceiptPhoto {
  const ReceiptPhoto(this.bytes, this.mimeType);
  final Uint8List bytes;
  final String mimeType;

  /// The type from the first bytes, because gallery names are unreliable.
  static String? typeOf(Uint8List bytes) {
    bool starts(List<int> signature) =>
        bytes.length > signature.length &&
        Iterable<int>.generate(
          signature.length,
        ).every((i) => bytes[i] == signature[i]);
    if (starts(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
    if (starts(const [0x52, 0x49, 0x46, 0x46])) return 'image/webp';
    return null;
  }
}

class PhotoProblem implements Exception {
  const PhotoProblem(this.message);
  final String message;
}

/// Takes or picks up to [limit] photos. Tests replace it.
typedef ReceiptPhotoSource =
    Future<List<ReceiptPhoto>> Function(ImageSource source, int limit);

const maxReceiptPhotos = 5;
const _maxPhotoBytes = 4400000;

/// Shrinks to what a vision model can use: receipt print stays legible at
/// 1500 px wide, and the tall limit keeps long receipts and screenshots whole.
Future<List<ReceiptPhoto>> pickReceiptPhotos(
  ImageSource source,
  int limit,
) async {
  const width = 1500.0, height = 4000.0, quality = 80;
  final picker = ImagePicker();
  final List<XFile> files;
  try {
    if (source == ImageSource.gallery && limit > 1) {
      files = await picker.pickMultiImage(
        maxWidth: width,
        maxHeight: height,
        imageQuality: quality,
        limit: limit,
      );
    } else {
      final file = await picker.pickImage(
        source: source,
        maxWidth: width,
        maxHeight: height,
        imageQuality: quality,
      );
      files = [?file];
    }
  } catch (_) {
    throw PhotoProblem(
      source == ImageSource.camera
          ? 'Kamera tidak bisa dibuka. Periksa izin kamera untuk Rumpun.'
          : 'Galeri tidak bisa dibuka. Periksa izin foto untuk Rumpun.',
    );
  }
  final photos = <ReceiptPhoto>[];
  for (final file in files.take(limit)) {
    final bytes = await file.readAsBytes();
    final type = ReceiptPhoto.typeOf(bytes);
    if (type == null) {
      throw const PhotoProblem('Pakai foto JPG, PNG, atau WebP.');
    }
    if (bytes.length > _maxPhotoBytes) {
      throw const PhotoProblem(
        'Foto itu terlalu besar. Potong dulu, atau foto per bagian.',
      );
    }
    photos.add(ReceiptPhoto(bytes, type));
  }
  return photos;
}

class ReceiptDestination {
  const ReceiptDestination(this.key, this.label);
  final String key;
  final String label;

  static const fridge = ReceiptDestination('fridge', 'Kulkas');
  static const freezer = ReceiptDestination('freezer', 'Freezer');
  static const shelf = ReceiptDestination('shelf', 'Rak');
  static const stock = ReceiptDestination('stock', 'Stok');
  static const skip = ReceiptDestination('skip', 'Tidak disimpan');
  static const all = [fridge, freezer, shelf, stock, skip];

  static ReceiptDestination of(String key) =>
      all.firstWhere((place) => place.key == key, orElse: () => skip);
}

/// An item already in Stok that a receipt line adds to.
class StockMatch {
  const StockMatch({
    required this.id,
    required this.name,
    required this.quantity,
    required this.unit,
  });
  final String id;
  final String name;
  final double quantity;
  final String unit;
}

class ReceiptLine {
  const ReceiptLine({
    this.raw,
    this.name = '',
    this.quantity,
    this.unit = 'pcs',
    this.price,
    this.destination = ReceiptDestination.skip,
    this.group,
    this.match,
    this.unsure = const {},
    this.lowConfidence = false,
  });

  factory ReceiptLine.fromJson(Map<String, dynamic> json) {
    final match = json['match'] as Map<String, dynamic>?;
    return ReceiptLine(
      raw: json['raw'] as String?,
      name: json['name'] as String? ?? '',
      quantity: (json['quantity'] as num?)?.toDouble(),
      unit: json['unit'] as String? ?? 'pcs',
      price: json['price_atomic'] as int?,
      destination: ReceiptDestination.of(json['destination'] as String),
      group: json['group'] as String?,
      match: match == null
          ? null
          : StockMatch(
              id: match['id'] as String,
              name: match['name'] as String,
              quantity: (match['quantity'] as num).toDouble(),
              unit: match['unit'] as String,
            ),
      unsure: (json['unsure'] as List? ?? const []).cast<String>().toSet(),
      lowConfidence: json['confidence'] == 'low',
    );
  }

  /// Printed text, for comparing with the paper.
  final String? raw;
  final String name;
  final double? quantity;
  final String unit;
  final int? price;
  final ReceiptDestination destination;
  final String? group;
  final StockMatch? match;
  final Set<String> unsure;
  final bool lowConfidence;

  bool get kept => destination != ReceiptDestination.skip;
  bool get goesToStock => destination == ReceiptDestination.stock;

  /// Worth a look before saving.
  bool get doubtful => kept && (lowConfidence || unsure.isNotEmpty);

  /// Cannot be saved until someone fills this in.
  bool get unfinished =>
      kept && (name.trim().isEmpty || (goesToStock && (quantity ?? 0) <= 0));

  ReceiptLine moveTo(ReceiptDestination place) => ReceiptLine(
    raw: raw,
    name: name,
    quantity: quantity,
    unit: unit,
    price: price,
    destination: place,
    group: group,
    match: match,
    unsure: unsure,
    lowConfidence: lowConfidence,
  );

  Map<String, dynamic> toJson() => {
    'name': name.trim(),
    'quantity': quantity,
    'unit': unit,
    'destination': destination.key,
    if (goesToStock) ...{'group': group, 'stock_item_id': match?.id},
  };
}

class ParsedGroceryReceipt {
  const ParsedGroceryReceipt({
    this.store,
    this.purchasedOn,
    this.total,
    required this.linesTotal,
    required this.totalStatus,
    required this.incomplete,
    this.savedBefore,
    required this.lines,
  });

  factory ParsedGroceryReceipt.fromJson(Map<String, dynamic> json) {
    final saved = json['already_saved'] as Map<String, dynamic>?;
    return ParsedGroceryReceipt(
      store: json['store'] as String?,
      purchasedOn: json['purchased_on'] == null
          ? null
          : DateTime.parse(json['purchased_on'] as String),
      total: json['total_atomic'] as int?,
      linesTotal: json['lines_total_atomic'] as int,
      totalStatus: json['total_status'] as String,
      incomplete: json['incomplete'] as bool,
      savedBefore: saved == null
          ? null
          : (
              saved['saved_by'] as String?,
              DateTime.parse(saved['saved_at'] as String).toLocal(),
            ),
      lines: [
        for (final item in json['items'] as List)
          ReceiptLine.fromJson(item as Map<String, dynamic>),
      ],
    );
  }

  final String? store;
  final DateTime? purchasedOn;
  final int? total;
  final int linesTotal;
  final String totalStatus;
  final bool incomplete;

  /// Who saved a receipt with the same date and total, and when.
  final (String?, DateTime)? savedBefore;
  final List<ReceiptLine> lines;
}

class SavedStock {
  const SavedStock(this.name, this.added, this.quantity, this.unit);
  final String name;
  final double added;
  final double quantity;
  final String unit;
}

class SavedReceipt {
  const SavedReceipt({
    required this.pantryCount,
    required this.stockCount,
    required this.stock,
  });

  factory SavedReceipt.fromJson(Map<String, dynamic> json) => SavedReceipt(
    pantryCount: json['pantry_count'] as int,
    stockCount: json['stock_count'] as int,
    stock: [
      for (final item in (json['stock'] as List).cast<Map<String, dynamic>>())
        SavedStock(
          item['name'] as String,
          (item['added'] as num).toDouble(),
          (item['quantity'] as num).toDouble(),
          item['unit'] as String,
        ),
    ],
  );

  final int pantryCount;
  final int stockCount;
  final List<SavedStock> stock;
}

class ReceiptRepository {
  ReceiptRepository(this.auth);
  final AuthRepository auth;
  final _random = Random.secure();

  /// Upload on a slow connection, plus up to ninety seconds of reading.
  static const readTimeout = Duration(seconds: 150);

  String newClientId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<ParsedGroceryReceipt> read(List<ReceiptPhoto> photos) async =>
      ParsedGroceryReceipt.fromJson(
        (await auth.groceryReceiptRequest(
              '/parse',
              body: {
                'photos': [
                  for (final photo in photos)
                    {
                      'image_base64': base64Encode(photo.bytes),
                      'mime_type': photo.mimeType,
                    },
                ],
              },
              timeout: readTimeout,
            ))
            as Map<String, dynamic>,
      );

  Future<SavedReceipt> save(
    String clientId,
    ParsedGroceryReceipt receipt,
    List<ReceiptLine> lines,
  ) async => SavedReceipt.fromJson(
    (await auth.groceryReceiptRequest(
          '',
          body: {
            'client_id': clientId,
            'store': receipt.store,
            'purchased_on': receipt.purchasedOn == null
                ? null
                : isoDate(receipt.purchasedOn!),
            'total_atomic': receipt.total,
            'items': [
              for (final line in lines)
                if (line.kept) line.toJson(),
            ],
          },
        ))
        as Map<String, dynamic>,
  );
}

/// A short title and what to do next for everything that can stop a scan.
(String, String) describeScanError(Object error) {
  if (error is PhotoProblem) return ('Foto belum bisa dipakai', error.message);
  if (error is NetworkException) {
    return (
      'Belum tersambung',
      '${error.message} Fotonya masih ada di sini, jadi tinggal coba lagi.',
    );
  }
  if (error is ApiException) {
    return switch (error.code) {
      'receipt_parser_unavailable' => (
        'Pembaca struk belum aktif',
        'Server ini belum disambungkan ke pembaca struk. Belanjaan tetap bisa ditambah satu per satu di Dapur dan Stok.',
      ),
      'receipt_unreadable' ||
      'receipt_photo_invalid' => ('Foto tidak terbaca', error.message),
      'receipt_no_items' => (
        'Tidak ada barang ditemukan',
        'Pastikan bagian daftar barang ikut terfoto, lalu coba lagi.',
      ),
      'receipt_timeout' => ('Terlalu lama dibaca', error.message),
      'rate_limit_exceeded' => (
        'Terlalu sering memindai',
        'Sudah banyak struk dibaca dalam satu jam ini. Coba lagi nanti.',
      ),
      'validation_error' => (
        'Foto belum bisa dikirim',
        'Kurangi jumlah fotonya atau potong bagian yang tidak perlu.',
      ),
      _ => ('Struk gagal dibaca', error.message),
    };
  }
  return ('Struk gagal dibaca', describeAuthError(error));
}
