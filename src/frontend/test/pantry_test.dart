import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/main.dart';
import 'package:rumpun_frontend/lists/lists_repository.dart';
import 'package:rumpun_frontend/pantry/pantry_repository.dart';

import 'fake_backend.dart';

String _daysAgo(int days) {
  final now = DateTime.now();
  return isoDate(DateTime(now.year, now.month, now.day - days));
}

Map<String, dynamic> _pantryItem(
  String id,
  String name, {
  String storage = 'fridge',
  int age = 0,
  String? quantity,
  String? useBy,
}) => {
  'id': id,
  'client_id': 'c-$id',
  'name': name,
  'quantity': quantity,
  'storage': storage,
  'stored_on': _daysAgo(age),
  'use_by': useBy,
  'note': null,
  'added_by': signedInName,
  'created_at': '2026-10-10T10:00:00Z',
};

Map<String, dynamic> _suggestion({String title = 'Tumis bayam bawang putih'}) =>
    {
      'id': 'sug-1',
      'created_at': '2026-10-30T04:15:00Z',
      'created_by': signedInName,
      'note': null,
      'servings': 2,
      'recipes': [
        {
          'title': title,
          'summary': 'Sayur cepat untuk makan siang.',
          'minutes': 15,
          'servings': 2,
          'difficulty': 'mudah',
          'method': 'Tumis',
          'uses': [
            {'pantry_item_id': 'p1', 'name': 'Bayam', 'amount': '1 ikat'},
          ],
          'extra': [
            {'name': 'Bawang putih', 'amount': '3 siung'},
          ],
          'steps': ['Cuci bayam.', 'Tumis bawang putih lalu masukkan bayam.'],
        },
      ],
    };

Future<FakeBackend> _openDaftar(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  void Function(FakeBackend backend)? seed,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fake = fakeAuth(withStoredToken: true);
  seed?.call(fake.backend);
  await tester.pumpWidget(RumpunApp(auth: fake.repository));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Daftar'));
  await tester.pumpAndSettle();
  return fake.backend;
}

/// The page's own list, not the scrollable inside a text field.
final _page = find.descendant(
  of: find.byType(ListView).hitTestable().last,
  matching: find.byType(Scrollable),
).first;

Finder _inSheet(Finder finder) =>
    find.descendant(of: find.byType(BottomSheet), matching: finder);

void main() {
  testWidgets('checking a purchase adds it to Dapur and keeps the row', (tester) async {
    final backend = await _openDaftar(
      tester,
      seed: (backend) => backend.lists.add({
        'id': 'list-a',
        'name': 'Pasar Sabtu',
        'kind': 'checklist',
        'version': 1,
        'body': '',
        'created_by': signedInName,
        'items': [
          {
            'id': 'i1',
            'text': 'Bayam',
            'quantity': '1 ikat',
            'note': 'Untuk makan siang',
            'checked': false,
            'checked_by': null,
            'added_by': signedInName,
          },
        ],
      }),
    );
    await tester.tap(find.text('Pasar Sabtu'));
    await tester.pumpAndSettle();
    expect(find.textContaining('otomatis masuk Dapur'), findsOneWidget);
    expect(find.text('Masukkan ke dapur'), findsNothing);

    await tester.tap(find.text('Bayam'));
    await tester.pumpAndSettle();
    expect(find.text('Sudah dibeli (1)'), findsOneWidget);
    expect(find.text('Bayam'), findsOneWidget);
    expect(find.text('Bayam masuk Dapur'), findsOneWidget);
    expect((backend.lists.single['items'] as List).single['checked'], isTrue);
    expect(backend.pantry.single, containsPair('client_id', 'list-item-i1'));
    expect(backend.pantry.single, containsPair('storage', 'fridge'));
    expect(backend.pantry.single, containsPair('quantity', '1 ikat'));
    expect(backend.pantry.single, containsPair('note', 'Untuk makan siang'));

    await tester.tap(find.text('Bayam'));
    await tester.pumpAndSettle();
    expect(backend.pantry, isEmpty);
    expect((backend.lists.single['items'] as List).single['checked'], isFalse);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Bayam'));
    await tester.pumpAndSettle();
    expect(backend.pantry, hasLength(1));
    await tester.tap(find.text('Lihat').last);
    await tester.pumpAndSettle();
    expect(find.text('Bayam'), findsOneWidget);
    expect(find.text('1 ikat'), findsOneWidget);
    expect(find.text('Cari ide masak'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('repeated checks do not recreate consumed purchases', () async {
    final fake = fakeAuth(withStoredToken: true);
    await fake.repository.restore();
    final lists = ListsRepository(fake.repository);
    final pantry = PantryRepository(fake.repository);
    final list = await lists.create('Pasar', 'checklist');
    final item = await lists.addItem(
      list.summary.id,
      clientId: 'purchase-1',
      text: 'Beras',
    );
    await lists.editItem(list.summary.id, item.id, {'checked': true});
    await lists.editItem(list.summary.id, item.id, {'checked': true});
    expect(fake.backend.pantry, hasLength(1));
    await pantry.consume([fake.backend.pantry.single['id'] as String]);
    await lists.editItem(list.summary.id, item.id, {'checked': true});
    expect(fake.backend.pantry, isEmpty);
    expect((await lists.detail(list.summary.id)).items.single.checked, isTrue);
  });

  testWidgets('Dapur lists items by storage and edits them', (tester) async {
    final backend = await _openDaftar(
      tester,
      seed: (backend) => backend.pantry.addAll([
        _pantryItem('p1', 'Bayam', age: 5, quantity: '1 ikat'),
        _pantryItem('p2', 'Ayam fillet', storage: 'freezer', age: 2),
        _pantryItem('p3', 'Tahu', age: 1, useBy: _daysAgo(1)),
      ]),
    );
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();

    expect(
      find.text('3 bahan. Paling lama: Bayam, disimpan 5 hari lalu.'),
      findsOneWidget,
    );
    expect(find.textContaining('Disimpan 5 hari lalu'), findsOneWidget);
    expect(find.text('Lewat tanggal'), findsOneWidget);
    expect(find.text('Habiskan segera'), findsNothing);

    await tester.tap(find.text('Tambah bahan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simpan bahan'));
    await tester.pumpAndSettle();
    expect(find.text('Nama bahan wajib diisi.'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Bahan'),
      'Kecap  manis',
    );
    await tester.tap(_inSheet(find.text('Rak')));
    await tester.tap(find.text('Simpan bahan'));
    await tester.pumpAndSettle();
    expect(backend.pantry.last['name'], 'Kecap manis');
    expect(backend.pantry.last['storage'], 'shelf');
    await tester.scrollUntilVisible(find.text('Kecap manis'), 150, scrollable: _page);
    expect(find.text('Kecap manis'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Ayam fillet'), -150, scrollable: _page);
    await tester.tap(find.text('Ayam fillet'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sudah habis'));
    await tester.pumpAndSettle();
    expect(backend.pantry.any((p) => p['id'] == 'p2'), isFalse);
    expect(find.text('Ayam fillet'), findsNothing);
  });

  testWidgets('empty Dapur explains itself and cannot ask for ideas', (
    tester,
  ) async {
    await _openDaftar(tester);
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();
    expect(find.text('Dapur masih kosong'), findsOneWidget);
    final ideas = tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text('Cari ide masak'),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    );
    expect(ideas.onPressed, isNull);
  });

  testWidgets('recipe ideas render like a cookbook page and use up items', (
    tester,
  ) async {
    final backend = await _openDaftar(
      tester,
      seed: (backend) {
        backend.pantry.addAll([
          _pantryItem('p1', 'Bayam', quantity: '1 ikat'),
          _pantryItem('p2', 'Tahu'),
        ]);
        backend.latestSuggestion = _suggestion();
        backend.ideasReply = (_) => _suggestion(title: 'Sup bayam tahu');
      },
    );
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cari ide masak'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Ide dari'), findsOneWidget);
    expect(find.textContaining(signedInName), findsWidgets);
    expect(find.text('Tumis bayam bawang putih'), findsOneWidget);
    for (final label in ['Porsi', 'Cara', 'Menit', 'Tingkat']) {
      expect(find.text(label), findsWidgets);
    }
    expect(find.text('Tumis'), findsOneWidget);
    expect(find.text('Mudah'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Cara membuat'), 200, scrollable: _page);
    expect(find.text('Bahan'), findsOneWidget);
    expect(find.text('dari dapur'), findsOneWidget);
    expect(find.text('perlu ada'), findsOneWidget);
    expect(find.text('Cuci bayam.'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Sudah dimasak'), 200, scrollable: _page);
    await tester.ensureVisible(find.text('Sudah dimasak'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sudah dimasak'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus 1 bahan dari dapur'));
    await tester.pumpAndSettle();
    expect(backend.lastConsumed, ['p1']);
    expect(backend.pantry.map((p) => p['id']), ['p2']);

    await tester.ensureVisible(find.byTooltip('Tambah porsi'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Tambah porsi'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Mau masak apa? (opsional)'),
      'tanpa santan',
    );
    await tester.ensureVisible(find.text('Cari ide masak'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cari ide masak'));
    await tester.pumpAndSettle();
    expect(backend.lastIdeasBody, {'note': 'tanpa santan', 'servings': 3});
    expect(find.text('Sup bayam tahu'), findsOneWidget);
  });

  testWidgets('ideas show the server reason when unavailable', (tester) async {
    await _openDaftar(
      tester,
      seed: (backend) => backend.pantry.add(_pantryItem('p1', 'Bayam')),
    );
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cari ide masak'));
    await tester.pumpAndSettle();
    expect(find.text('Belum ada ide masak'), findsOneWidget);
    await tester.tap(find.text('Cari ide masak'));
    await tester.pumpAndSettle();
    expect(find.text('Ide masak belum diaktifkan di server.'), findsOneWidget);
  });

  testWidgets('soap stored as food moves to Stok', (tester) async {
    final backend = await _openDaftar(
      tester,
      seed: (backend) => backend.pantry.add(_pantryItem('p1', 'Lifebuoy')),
    );
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lifebuoy'));
    await tester.pumpAndSettle();
    final move = _inSheet(find.text('Bukan makanan, pindahkan ke Stok'));
    await tester.ensureVisible(move);
    await tester.pumpAndSettle();
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(find.text('Lifebuoy pindah ke Stok.'), findsOneWidget);
    expect(backend.pantry, isEmpty);
    expect(backend.stock.single['name'], 'Lifebuoy');
  });

  testWidgets('Dapur and recipes fit a 360 px phone with large text', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    addTearDown(() => FlutterError.onError = previous);
    FlutterError.onError = errors.add;
    await _openDaftar(
      tester,
      size: const Size(360, 720),
      seed: (backend) {
        backend.pantry.add(
          _pantryItem(
            'p1',
            'Bayam hijau segar dari pasar pagi',
            age: 3,
            quantity: '2 ikat besar',
            useBy: _daysAgo(0),
          ),
        );
        backend.latestSuggestion = _suggestion();
      },
    );
    await tester.tap(find.text('Dapur'));
    await tester.pumpAndSettle();
    FlutterError.onError = previous;
    await tester.scrollUntilVisible(find.text('Habiskan segera'), 150, scrollable: _page);
    expect(find.text('Habiskan segera'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Cari ide masak'), -150, scrollable: _page);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cari ide masak'));
    await tester.pumpAndSettle();
    FlutterError.onError = errors.add;
    await tester.scrollUntilVisible(find.text('Sudah dimasak'), 200, scrollable: _page);
    FlutterError.onError = previous;
    expect(errors.map((e) => e.exceptionAsString()), isEmpty);
  });
}
