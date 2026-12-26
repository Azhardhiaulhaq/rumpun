import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/finance/quick_record_sheet.dart';
import 'package:rumpun_frontend/main.dart';
import 'package:rumpun_frontend/receipts/receipt_repository.dart';
import 'package:rumpun_frontend/receipts/receipt_scan_screen.dart';

import 'fake_backend.dart';
import 'real_fonts.dart';

/// A one-pixel PNG, so the preview really decodes.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

Map<String, dynamic> _line(
  String? name, {
  String? raw,
  num? quantity = 1,
  String unit = 'pcs',
  int? price = 10000,
  String to = 'fridge',
  String? group,
  String confidence = 'high',
  List<String> unsure = const [],
  Map<String, dynamic>? match,
}) => {
  'raw': raw ?? name?.toUpperCase(),
  'name': name,
  'quantity': quantity,
  'unit': unit,
  'price_atomic': price,
  'destination': to,
  'group': group,
  'confidence': confidence,
  'unsure': unsure,
  'match': match,
};

Map<String, dynamic> _receipt(
  List<Map<String, dynamic>> items, {
  int? total = 101000,
  String status = 'match',
  int? linesTotal,
  bool incomplete = false,
  Map<String, dynamic>? alreadySaved,
}) => {
  'store': 'Superindo Cinere',
  'purchased_on': '2026-12-20',
  'currency': 'IDR',
  'total_atomic': total,
  'lines_total_atomic': linesTotal ?? total ?? 0,
  'total_status': status,
  'incomplete': incomplete,
  'already_saved': alreadySaved,
  'items': items,
};

Map<String, dynamic> _soapMatch(FakeBackend backend) => {
  'id': backend.stock.first['id'],
  'name': 'Sabun cuci piring',
  'quantity': 1,
  'unit': 'botol',
};

/// Opens the scan from the first Daftar tab.
Future<FakeBackend> _openScan(
  WidgetTester tester, {
  Size size = const Size(411, 891),
  double textScale = 1,
  Object Function(FakeBackend backend)? reply,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(() => ReceiptScanScreen.photoSource = pickReceiptPhotos);
  ReceiptScanScreen.photoSource = (source, limit) async => [
    ReceiptPhoto(_png, 'image/png'),
  ];
  final fake = fakeAuth(
    withStoredToken: true,
    accounts: [account(name: 'BCA', balance: 5000000, kind: 'bank')],
    accountList: [
      {
        'id': bcaId,
        'name': 'BCA',
        'kind': 'bank',
        'currency': 'IDR',
        'visibility': 'household',
        'minor_unit': 0,
      },
    ],
  );
  fake.backend.addStock('Sabun cuci piring', unit: 'botol', group: 'kitchen');
  if (reply != null) fake.backend.receiptReply = reply(fake.backend);
  await tester.pumpWidget(RumpunApp(auth: fake.repository));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Daftar'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Pindai struk belanja'));
  await tester.pumpAndSettle();
  return fake.backend;
}

Future<void> _tapText(WidgetTester tester, String text) async {
  if (find.text(text).evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      find.text(text),
      200,
      scrollable: find.byType(Scrollable).hitTestable().last,
    );
  }
  await tester.ensureVisible(find.text(text).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

/// One photo, read, and on to the review.
Future<void> _read(WidgetTester tester) async {
  await _tapText(tester, 'Foto struk');
  await _tapText(tester, 'Baca struk');
}

List<Map<String, dynamic>> _savedItems(FakeBackend backend) =>
    (backend.receiptSaves.last['items'] as List).cast<Map<String, dynamic>>();

void main() {
  setUpAll(loadRealFonts);

  testWidgets('several photos are read, reviewed, and saved in one go', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (backend) => _receipt([
        _line('Telur Ayam 10 butir', unit: 'pak', price: 28500),
        _line('Nugget Ayam 500 g', to: 'freezer', price: 41000),
        _line(
          'Sunlight 755 ml',
          raw: 'SNLGHT 755',
          to: 'stock',
          group: 'kitchen',
          quantity: 2,
          unit: 'botol',
          price: 36500,
          match: _soapMatch(backend),
        ),
        _line('Tisu', raw: 'TS GLG', to: 'stock', group: 'bath', quantity: 3),
        _line('Diskon member', to: 'skip', price: -5000),
      ]),
    );
    expect(find.text('Baca struk'), findsNothing);
    await _tapText(tester, 'Foto struk');
    await _tapText(tester, 'Pilih dari galeri');
    expect(find.text('Hapus foto 2'), findsOneWidget);
    await _tapText(tester, 'Baca struk');
    expect(backend.lastReceiptPhotos!['photos'], hasLength(2));
    expect(
      (backend.lastReceiptPhotos!['photos'] as List).first['mime_type'],
      'image/png',
    );

    expect(find.text('Superindo Cinere'), findsOneWidget);
    expect(find.text('Harga semua baris cocok dengan total.'), findsOneWidget);
    expect(find.text('Perlu dicek (1)'), findsNothing);
    expect(
      find.text('Menambah Sabun cuci piring di Stok, jadi 3 botol'),
      findsOneWidget,
    );
    expect(find.text('2 ke Dapur, 2 ke Stok'), findsOneWidget);
    // Nothing is written before the confirmation.
    expect(backend.pantry, isEmpty);
    expect(backend.stock.single['quantity'], 1);

    await _tapText(tester, 'Simpan 4 barang');
    expect(find.text('Belanjaan tersimpan'), findsOneWidget);
    expect(
      find.text('2 bahan masuk Dapur dan 2 barang masuk Stok.'),
      findsOneWidget,
    );
    expect(find.text('Tambah 2, sekarang 3 botol'), findsOneWidget);
    expect(backend.pantry.map((p) => (p['name'], p['storage'])), [
      ('Telur Ayam 10 butir', 'fridge'),
      ('Nugget Ayam 500 g', 'freezer'),
    ]);
    expect(backend.stock.map((s) => (s['name'], s['quantity'])), [
      ('Sabun cuci piring', 3),
      ('Tisu', 3),
    ]);
    expect(backend.receiptSaves.single['purchased_on'], '2026-12-20');
    expect(backend.lastTransactionBody, isNull);
  });

  testWidgets('the total is offered to Catat and never posted by itself', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt([_line('Telur')]),
    );
    await _read(tester);
    await _tapText(tester, 'Simpan 1 barang');
    expect(find.textContaining('Superindo Cinere, 20 Des'), findsOneWidget);
    expect(backend.lastTransactionBody, isNull);
    await _tapText(tester, 'Catat pengeluaran');
    expect(find.byType(QuickRecordSheet), findsOneWidget);
    expect(find.text('101.000'), findsOneWidget);
    expect(find.text('Superindo Cinere'), findsOneWidget);
    expect(find.text('20 Des 2026'), findsOneWidget);
    expect(backend.lastTransactionBody, isNull);

    await _tapText(tester, 'Catat pengeluaran');
    expect(backend.lastTransactionBody!['amount_atomic'], 101000);
    expect(backend.lastTransactionBody!['description'], 'Superindo Cinere');
    expect(find.text('Pengeluaran sudah dicatat'), findsOneWidget);
    expect(find.text('Catat pengeluarannya juga?'), findsNothing);
    await _tapText(tester, 'Selesai');
    expect(find.text('Pindai struk belanja'), findsOneWidget);
  });

  testWidgets('doubtful lines come first and must be completed', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt(
        [
          _line('Beras 5 kg', to: 'shelf'),
          _line(
            null,
            raw: 'B?? SBN',
            quantity: null,
            to: 'stock',
            group: 'other',
            confidence: 'low',
            unsure: ['name', 'quantity'],
          ),
          _line('Susu', confidence: 'low'),
        ],
        total: 50000,
        linesTotal: 47500,
        status: 'mismatch',
      ),
    );
    await _read(tester);
    expect(find.text('Harga tidak cocok dengan total'), findsOneWidget);
    expect(find.textContaining('Kurang Rp\u00A02.500'), findsOneWidget);
    expect(find.text('Perlu dicek (2)'), findsOneWidget);
    expect(
      find.text('Nama tidak terbaca. Jumlah tidak terbaca'),
      findsOneWidget,
    );
    expect(find.text('Di struk: B?? SBN'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Nama belum diisi')).dy,
      lessThan(tester.getTopLeft(find.text('Beras 5 kg')).dy),
    );

    // The button leads to what is missing instead of saving a guess.
    await _tapText(tester, 'Lengkapi 1 barang dulu');
    expect(find.text('Periksa barang'), findsOneWidget);
    expect(backend.receiptSaves, isEmpty);
    await _tapText(tester, 'Pakai ini');
    expect(find.text('Nama barang wajib diisi.'), findsOneWidget);
    expect(find.text('Isi jumlah untuk Stok.'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Barang'),
      'sabun CUCI piring',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Jumlah'), '4');
    await _tapText(tester, 'Pakai ini');
    // Typing a name that is already in Stok joins that item, visibly.
    expect(
      find.text('Menambah Sabun cuci piring di Stok, jadi 5 botol'),
      findsOneWidget,
    );
    expect(find.text('Perlu dicek (1)'), findsOneWidget);
    await _tapText(tester, 'Simpan 3 barang');
    expect(backend.stock.single['quantity'], 5);
  });

  testWidgets('lines can be moved, skipped in place, and taken back', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt([
        _line('Lifebuoy', to: 'fridge'),
        _line('Roti tawar'),
        _line('Es krim', to: 'freezer'),
        _line('Kantong plastik', to: 'skip', price: 200),
      ]),
    );
    await _read(tester);
    await _tapText(tester, 'Lifebuoy');
    await _tapText(tester, 'Stok');
    expect(find.text('Masuk ke'), findsOneWidget);
    await _tapText(tester, 'Mandi & perawatan');
    await _tapText(tester, 'Pakai ini');
    expect(find.text('Stok (1)'), findsOneWidget);

    final before = tester.getTopLeft(find.text('Es krim')).dy;
    await tester.tap(find.byTooltip('Lewati Roti tawar'));
    await tester.pumpAndSettle();
    expect(find.text('Dilewati, tidak disimpan'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Es krim')).dy, closeTo(before, 24));
    expect(find.text('Simpan 2 barang'), findsOneWidget);
    await tester.tap(find.byTooltip('Simpan juga Roti tawar'));
    await tester.pumpAndSettle();
    expect(find.text('Simpan 3 barang'), findsOneWidget);
    await tester.tap(find.byTooltip('Lewati Es krim'));
    await tester.pumpAndSettle();

    // A bag was skipped by the reader, so taking it back asks where it goes.
    final bag = find.byTooltip('Simpan juga Kantong plastik');
    await tester.ensureVisible(bag);
    await tester.pumpAndSettle();
    await tester.tap(bag);
    await tester.pumpAndSettle();
    await _tapText(tester, 'Pakai ini');
    expect(find.text('Pilih tempat simpannya.'), findsOneWidget);
    await _tapText(tester, 'Rak');
    await _tapText(tester, 'Pakai ini');

    await _tapText(tester, 'Simpan 3 barang');
    expect(_savedItems(backend).map((i) => (i['name'], i['destination'])), [
      ('Lifebuoy', 'stock'),
      ('Roti tawar', 'fridge'),
      ('Kantong plastik', 'shelf'),
    ]);
    expect(_savedItems(backend).first['group'], 'bath');
  });

  testWidgets('a lost answer and an impatient double tap save once', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt([_line('Tisu', to: 'stock', group: 'bath')]),
    );
    await _read(tester);
    backend.dropNextReceiptAnswer = true;
    await _tapText(tester, 'Simpan 1 barang');
    expect(find.textContaining('Belum tersimpan.'), findsOneWidget);
    expect(find.textContaining('tidak akan tercatat dua kali'), findsOneWidget);
    backend.latency = const Duration(milliseconds: 100);
    final button = find.text('Simpan 1 barang');
    await tester.tap(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Belanjaan tersimpan'), findsOneWidget);
    expect(backend.receiptSaves, hasLength(2));
    expect(
      backend.receiptSaves.map((s) => s['client_id']).toSet(),
      hasLength(1),
    );
    expect(backend.stock.last['quantity'], 1);
  });

  testWidgets('changes made after a save that did arrive are not doubled', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt([_line('Telur'), _line('Roti')]),
    );
    await _read(tester);
    backend.dropNextReceiptAnswer = true;
    await _tapText(tester, 'Simpan 2 barang');
    await tester.tap(find.byTooltip('Lewati Roti'));
    await tester.pumpAndSettle();
    await _tapText(tester, 'Simpan 1 barang');
    expect(find.textContaining('percobaan sebelumnya'), findsOneWidget);
    expect(backend.pantry, hasLength(2));
  });

  for (final (reply, title) in <(Object, String)>[
    ((503, 'receipt_parser_unavailable', 'Off'), 'Pembaca struk belum aktif'),
    ((422, 'receipt_unreadable', 'Foto ulang.'), 'Foto tidak terbaca'),
    ((422, 'receipt_no_items', 'Kosong'), 'Tidak ada barang ditemukan'),
    ((504, 'receipt_timeout', 'Lama'), 'Terlalu lama dibaca'),
    ((502, 'receipt_parse_failed', 'Gagal'), 'Struk gagal dibaca'),
    ((429, 'rate_limit_exceeded', 'x'), 'Terlalu sering memindai'),
  ]) {
    testWidgets('"$title" keeps the photos for another try', (tester) async {
      final backend = await _openScan(tester, reply: (_) => reply);
      await _read(tester);
      expect(find.text(title), findsOneWidget);
      expect(find.text('Hapus foto 1'), findsOneWidget);
      backend.receiptReply = _receipt([_line('Telur')]);
      await _tapText(tester, 'Baca lagi');
      expect(find.text('Superindo Cinere'), findsOneWidget);
    });
  }

  testWidgets('offline keeps the photos, and stopping a read does too', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt([_line('Telur')]),
    );
    await _tapText(tester, 'Foto struk');
    backend.offline = true;
    await _tapText(tester, 'Baca struk');
    expect(find.text('Belum tersambung'), findsOneWidget);
    backend
      ..offline = false
      ..latency = const Duration(seconds: 30);
    await tester.ensureVisible(find.text('Baca lagi'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Baca lagi'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Membaca struk…'), findsOneWidget);
    await tester.tap(find.byTooltip('Berhenti membaca'));
    await tester.pump();
    expect(find.text('Hapus foto 1'), findsOneWidget);
    // The abandoned answer arrives later and changes nothing.
    await tester.pump(const Duration(seconds: 70));
    await tester.pumpAndSettle();
    expect(find.text('Superindo Cinere'), findsNothing);
    expect(find.text('Baca struk'), findsOneWidget);
  });

  testWidgets('photo problems and the photo limit are explained', (
    tester,
  ) async {
    await _openScan(tester);
    ReceiptScanScreen.photoSource = (_, _) async =>
        throw const PhotoProblem('Pakai foto JPG, PNG, atau WebP.');
    await _tapText(tester, 'Pilih dari galeri');
    expect(find.text('Pakai foto JPG, PNG, atau WebP.'), findsOneWidget);
    var asked = 0;
    ReceiptScanScreen.photoSource = (_, limit) async {
      asked = limit;
      return List.filled(9, ReceiptPhoto(_png, 'image/png'));
    };
    await _tapText(tester, 'Pilih dari galeri');
    expect(asked, maxReceiptPhotos);
    expect(find.text('Hapus foto 5'), findsOneWidget);
    expect(find.text('Hapus foto 6'), findsNothing);
    expect(find.text('Pilih dari galeri'), findsNothing);
    await _tapText(tester, 'Hapus foto 5');
    expect(find.text('Pilih dari galeri'), findsOneWidget);
  });

  testWidgets('leaving a review asks before throwing it away', (tester) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt(
        [_line('Telur')],
        incomplete: true,
        alreadySaved: {
          'saved_by': 'Bapak Budi',
          'saved_at': '2026-12-21T03:00:00Z',
        },
      ),
    );
    await _read(tester);
    expect(find.text('Mungkin ada baris yang terlewat'), findsOneWidget);
    expect(find.textContaining('Bapak Budi menyimpan struk'), findsOneWidget);
    await tester.tap(find.byTooltip('Kembali'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lanjut periksa'));
    await tester.pumpAndSettle();
    expect(find.text('Superindo Cinere'), findsOneWidget);
    await tester.tap(find.byTooltip('Kembali'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Buang hasilnya'));
    await tester.pumpAndSettle();
    expect(find.text('Belanja'), findsOneWidget);
    expect(backend.receiptSaves, isEmpty);
  });

  testWidgets('Catat leads to the same scan and closes once it is recorded', (
    tester,
  ) async {
    final backend = await _openScan(
      tester,
      reply: (_) => _receipt([_line('Telur')]),
    );
    await tester.tap(find.byTooltip('Kembali'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keuangan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Catat').last);
    await tester.pumpAndSettle();
    await _tapText(tester, 'Pindai');
    await _tapText(tester, 'Struk belanja, sekalian isi Dapur dan Stok');
    await _read(tester);
    await _tapText(tester, 'Simpan 1 barang');
    await _tapText(tester, 'Catat pengeluaran');
    await _tapText(tester, 'Catat pengeluaran');
    expect(backend.lastTransactionBody!['amount_atomic'], 101000);
    await _tapText(tester, 'Selesai');
    expect(find.byType(QuickRecordSheet), findsNothing);
    expect(backend.pantry, hasLength(1));
  });

  for (final (size, scale) in const [
    (Size(320, 640), 1.0),
    (Size(320, 640), 2.0),
    (Size(411, 891), 1.0),
  ]) {
    testWidgets('fits ${size.width.toInt()} wide at ${scale}x text', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      Future<void> check() async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }

      await _openScan(
        tester,
        size: size,
        textScale: scale,
        reply: (backend) => _receipt(
          [
            _line(
              'Sabun cuci piring jeruk nipis kemasan isi ulang 755 ml',
              to: 'stock',
              group: 'kitchen',
              quantity: 12,
              unit: 'botol',
              price: 1250000,
              confidence: 'low',
              match: _soapMatch(backend),
            ),
            _line('Telur'),
          ],
          status: 'mismatch',
          linesTotal: 90000,
        ),
      );
      await check();
      await _read(tester);
      await check();
      await _tapText(
        tester,
        'Sabun cuci piring jeruk nipis kemasan isi ulang 755 ml',
      );
      await check();
      await _tapText(tester, 'Pakai ini');
      await _tapText(tester, 'Simpan 2 barang');
      await check();
      semantics.dispose();
    });
  }

  test('photo types come from the bytes, not the name', () {
    Uint8List bytes(List<int> head) =>
        Uint8List.fromList([...head, ...List.filled(12, 0)]);
    expect(ReceiptPhoto.typeOf(bytes([0xFF, 0xD8, 0xFF])), 'image/jpeg');
    expect(ReceiptPhoto.typeOf(_png), 'image/png');
    expect(ReceiptPhoto.typeOf(bytes([0x47, 0x49, 0x46])), isNull);
    expect(ReceiptPhoto.typeOf(Uint8List(0)), isNull);
  });
}
