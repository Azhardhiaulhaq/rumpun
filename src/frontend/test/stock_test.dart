import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/main.dart';
import 'package:rumpun_frontend/stock/stock_repository.dart';
import 'package:rumpun_frontend/stock/stock_screen.dart';

import 'fake_backend.dart';
import 'real_fonts.dart';

Future<FakeBackend> _openStock(
  WidgetTester tester, {
  Size size = const Size(411, 891),
  double textScale = 1,
  bool canEdit = true,
  void Function(FakeBackend backend)? seed,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final fake = fakeAuth(withStoredToken: true);
  seed?.call(fake.backend);
  await tester.pumpWidget(RumpunApp(auth: fake.repository));
  await tester.pumpAndSettle();
  if (canEdit) {
    await tester.tap(find.text('Daftar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stok'));
  } else {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StockScreen(auth: fake.repository, canEdit: false),
        ),
      ),
    );
  }
  await tester.pumpAndSettle();
  return fake.backend;
}

void _seedShelf(FakeBackend backend) {
  backend
    ..addStock('Tisu', quantity: 6, min: 2, unit: 'rol')
    ..addStock('Sabun mandi', quantity: 2, min: 1, unit: 'botol')
    ..addStock('Odol', quantity: 0, unit: 'tube')
    ..addStock('Deterjen', quantity: 1, min: 1, unit: 'pak', group: 'clean');
}

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text)).dy;

final _sheet = find.byType(BottomSheet);
Finder _inSheet(Finder finder) => find.descendant(of: _sheet, matching: finder);

Future<void> _tapInSheet(WidgetTester tester, String text) async {
  final button = _inSheet(find.text(text));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('what to buy comes first and one tap uses or adds one', (
    tester,
  ) async {
    final backend = await _openStock(tester, seed: _seedShelf);
    expect(find.text('2 dari 4 barang perlu dibeli.'), findsOneWidget);
    expect(_top(tester, 'Odol'), lessThan(_top(tester, 'Deterjen')));
    expect(_top(tester, 'Deterjen'), lessThan(_top(tester, 'Sabun mandi')));
    expect(find.text('Habis'), findsOneWidget);
    expect(find.text('Menipis'), findsOneWidget);

    final useLast = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('Pakai satu Odol'),
        matching: find.byType(IconButton),
      ),
    );
    expect(useLast.onPressed, isNull);

    await tester.tap(find.byTooltip('Pakai satu Sabun mandi'));
    await tester.pumpAndSettle();
    expect(backend.stock[1]['quantity'], 1);
    expect(backend.stockAdjustments.single['delta'], -1);
    expect(find.text('Menipis'), findsNWidgets(2));
  });

  testWidgets('rows stay put while someone taps through several units', (
    tester,
  ) async {
    final backend = await _openStock(tester, seed: _seedShelf);
    final add = find.byTooltip('Tambah satu Odol');
    final before = tester.getCenter(add);
    // Faster than the server answers: every tap must still count.
    backend.latency = const Duration(milliseconds: 200);
    for (var i = 0; i < 4; i++) {
      await tester.tapAt(before);
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pumpAndSettle();
    expect(backend.stock[2]['quantity'], 4);
    // The status word disappears, but the button stays under the finger.
    expect((tester.getCenter(add) - before).distance, lessThan(12));
    // Refreshing files it under its group again.
    backend.latency = Duration.zero;
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stok'));
    await tester.pumpAndSettle();
    expect(_top(tester, 'Deterjen'), lessThan(_top(tester, 'Odol')));
  });

  testWidgets('a tap whose answer got lost is resent under the same key', (
    tester,
  ) async {
    final backend = await _openStock(tester, seed: _seedShelf);
    backend.dropNextStockAnswer = true;
    await tester.tap(find.byTooltip('Pakai satu Tisu'));
    await tester.pumpAndSettle();
    expect(find.text('Jumlah belum tersimpan.'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    await tester.tap(find.text('Kirim lagi'));
    await tester.pumpAndSettle();
    expect(find.text('Jumlah belum tersimpan.'), findsNothing);
    expect(backend.stock.first['quantity'], 5);
    final keys = backend.stockAdjustments.map((a) => a['client_id']).toSet();
    expect((backend.stockAdjustments.length, keys.length), (2, 1));

    // A new tap after a failure keeps both changes, in order.
    backend.dropNextStockAnswer = true;
    await tester.tap(find.byTooltip('Pakai satu Tisu'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Pakai satu Tisu'));
    await tester.pumpAndSettle();
    expect(backend.stock.first['quantity'], 3);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('Kirim lagi'), findsNothing);
  });

  testWidgets('one tap puts everything low on the shopping list', (
    tester,
  ) async {
    final backend = await _openStock(
      tester,
      seed: (backend) {
        _seedShelf(backend);
        backend.lists.add({
          'id': 'list-a',
          'name': 'Belanja bulanan',
          'kind': 'checklist',
          'version': 1,
          'body': '',
          'created_by': signedInName,
          'items': <Map<String, dynamic>>[],
        });
      },
    );
    await tester.tap(find.text('Masukkan 2 barang ke Belanja bulanan'));
    await tester.pumpAndSettle();
    final rows = (backend.lists.single['items'] as List);
    expect(rows.map((r) => r['text']), unorderedEquals(['Odol', 'Deterjen']));
    expect(find.text('2 barang masuk Belanja bulanan.'), findsOneWidget);
    expect(find.text('Ada di Belanja bulanan'), findsNWidgets(2));
    expect(find.textContaining('Masukkan 2 barang'), findsNothing);
    expect(
      find.text('Yang perlu dibeli sudah ada di daftar belanja.'),
      findsOneWidget,
    );

    // The shopping tab shows them straight away; buying restocks the item.
    await tester.tap(find.text('Belanja & catatan'));
    await tester.pumpAndSettle();
    expect(find.text('2 lagi'), findsOneWidget);
    await tester.tap(find.text('Belanja bulanan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Odol'));
    await tester.pumpAndSettle();
    expect(backend.stock[2]['quantity'], 1);
    expect(backend.pantry, isEmpty);
  });

  testWidgets('add an item, and a name that exists is explained in place', (
    tester,
  ) async {
    final backend = await _openStock(tester);
    expect(find.text('Stok masih kosong'), findsOneWidget);
    await tester.tap(find.text('Tambah barang'));
    await tester.pumpAndSettle();
    await _tapInSheet(tester, 'Simpan barang');
    expect(find.text('Nama barang wajib diisi.'), findsOneWidget);
    await tester.enterText(
      _inSheet(find.widgetWithText(TextField, 'Barang')),
      'Sampo',
    );
    await tester.enterText(
      _inSheet(find.widgetWithText(TextField, 'Jumlah')),
      '2,5',
    );
    await tester.pump();
    await _tapInSheet(tester, 'Mandi & perawatan');
    await _tapInSheet(tester, 'Simpan barang');
    expect(backend.stock.single, containsPair('quantity', 2.5));
    expect(backend.stock.single, containsPair('min_quantity', 1));
    expect(backend.stock.single, containsPair('group', 'bath'));
    expect(find.text('2,5'), findsOneWidget);

    await tester.tap(find.text('Tambah barang'));
    await tester.pumpAndSettle();
    await tester.enterText(
      _inSheet(find.widgetWithText(TextField, 'Barang')),
      'Sampo',
    );
    await _tapInSheet(tester, 'Simpan barang');
    expect(_inSheet(find.text('Sampo sudah ada.')), findsOneWidget);
    expect(backend.stock, hasLength(1));
  });

  testWidgets('a recount notices that the partner changed it meanwhile', (
    tester,
  ) async {
    final backend = await _openStock(tester, seed: _seedShelf);
    await tester.tap(find.text('Tisu'));
    await tester.pumpAndSettle();
    backend.stock.first['quantity'] = 5;
    await tester.enterText(
      _inSheet(find.widgetWithText(TextField, 'Jumlah')),
      '4',
    );
    await _tapInSheet(tester, 'Simpan');
    expect(find.textContaining('jadi 5 rol'), findsOneWidget);
    expect(backend.stock.first['quantity'], 5);
    await _tapInSheet(tester, 'Simpan');
    expect(backend.stock.first['quantity'], 4);
    expect(_sheet, findsNothing);
  });

  testWidgets('deleting asks first', (tester) async {
    final backend = await _openStock(tester, seed: _seedShelf);
    await tester.tap(find.text('Tisu'));
    await tester.pumpAndSettle();
    await _tapInSheet(tester, 'Hapus dari stok');
    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(backend.stock, hasLength(4));
    await _tapInSheet(tester, 'Hapus dari stok');
    await tester.tap(find.text('Hapus barang'));
    await tester.pumpAndSettle();
    expect(backend.stock.map((s) => s['name']), isNot(contains('Tisu')));
    expect(find.text('Tisu dihapus dari stok.'), findsOneWidget);
  });

  testWidgets('offline loading explains itself and recovers', (tester) async {
    final fresh = fakeAuth(withStoredToken: true);
    _seedShelf(fresh.backend);
    await fresh.repository.restore();
    fresh.backend.offline = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StockScreen(auth: fresh.repository, canEdit: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Stok belum termuat'), findsOneWidget);
    fresh.backend.offline = false;
    await tester.tap(find.text('Coba lagi'));
    await tester.pumpAndSettle();
    expect(find.text('Tisu'), findsOneWidget);
  });

  testWidgets('viewers and children see amounts without controls', (
    tester,
  ) async {
    await _openStock(tester, canEdit: false, seed: _seedShelf);
    expect(find.text('Sabun mandi'), findsOneWidget);
    expect(find.bySemanticsLabel('2 botol'), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);
    expect(find.text('Tambah barang'), findsNothing);
    expect(find.text('Pindai struk belanja'), findsNothing);
    await tester.tap(find.text('Sabun mandi'));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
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
      await _openStock(
        tester,
        size: size,
        textScale: scale,
        seed: (backend) => backend
          ..addStock(
            'Sabun cuci piring jeruk nipis kemasan isi ulang',
            quantity: 12.5,
            min: 20,
            unit: 'sachet',
            note: 'Lemari bawah wastafel',
          )
          ..addStock('Tisu', quantity: 6, unit: 'rol'),
      );
      expect(tester.takeException(), isNull);
      // A wrapped tab name would break inside the word.
      for (final tab in ['Dapur', 'Stok']) {
        expect(tester.getSize(find.text(tab)).height, lessThan(30));
      }
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await tester.scrollUntilVisible(
        find.text('Tisu'),
        150,
        scrollable: find.byType(Scrollable).hitTestable().last,
      );
      await tester.ensureVisible(find.text('Tisu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tisu'));
      await tester.pumpAndSettle();
      expect(_sheet, findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      semantics.dispose();
    });
  }

  test('quantities read and write the Indonesian way', () {
    expect(formatQuantity(2), '2');
    expect(formatQuantity(0.1 + 0.2), '0,3');
    expect(parseQuantityInput('1,5'), 1.5);
    expect(parseQuantityInput('banyak'), isNull);
    expect(parseQuantityInput('-1'), isNull);
  });

  test('the stock client talks to the documented routes', () async {
    final fake = fakeAuth(withStoredToken: true);
    await fake.repository.restore();
    final repo = StockRepository(fake.repository);
    final item = await repo.add('k1', {
      'name': 'Tisu',
      'unit': 'rol',
      'quantity': 1,
      'min_quantity': 0,
    });
    expect((await repo.adjust(item.id, 'a', -5)).quantity, 0);
    expect((await repo.toList()).added, ['Tisu']);
  });
}
