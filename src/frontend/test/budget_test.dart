import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/budget/budget_card.dart';
import 'package:rumpun_frontend/budget/budget_editor_screen.dart';
import 'package:rumpun_frontend/budget/budget_repository.dart';
import 'package:rumpun_frontend/budget/budget_screen.dart';
import 'package:rumpun_frontend/budget/weekly_export.dart';
import 'package:rumpun_frontend/budget/weekly_review_screen.dart';
import 'package:rumpun_frontend/main.dart';
import 'package:rumpun_frontend/push_notifications.dart';

import 'fake_backend.dart';

/// Recorded from the real API, so a contract change breaks these tests.
Map<String, dynamic> fixture(String name) =>
    jsonDecode(File('test/fixtures/$name.json').readAsStringSync())
        as Map<String, dynamic>;

FakeAuth _household() {
  final budget = fixture('budget');
  return fakeAuth(withStoredToken: true)
    ..backend.budget = budget
    ..backend.budgetWeek = fixture('budget_week')
    ..backend.customCategories.addAll([
      for (final pot in (budget['plan'] as Map)['pots'] as List)
        for (final category in (pot as Map)['categories'] as List)
          {
            'id': (category as Map)['id'],
            'name': category['name'],
            'category_type': 'expense',
            'transaction_count': 0,
          },
    ]);
}

Future<void> _open(
  WidgetTester tester,
  FakeAuth fake,
  Widget screen, {
  Size size = const Size(411, 891),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await fake.repository.restore();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: rumpunTheme(),
      home: screen,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _loadFonts() async {
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  for (final (family, files) in [
    (
      'NotoSans',
      [
        File('assets/fonts/NotoSans-Regular.ttf'),
        File('assets/fonts/NotoSans-Bold.ttf'),
      ],
    ),
    ('MaterialIcons', [icons]),
  ]) {
    final loader = FontLoader(family);
    for (final file in files) {
      loader.addFont(
        Future.value(ByteData.sublistView(file.readAsBytesSync())),
      );
    }
    await loader.load();
  }
}

void main() {
  testWidgets('the budget shows what is left and where it went', (
    tester,
  ) async {
    final fake = _household();
    await _open(
      tester,
      fake,
      BudgetScreen(auth: fake.repository),
      size: const Size(411, 1600),
    );

    expect(find.text('Rp 6.585.000'), findsOneWidget);
    expect(find.text('Lewat Rp 220.000'), findsOneWidget);
    expect(find.text('Kurang Rp 650.000'), findsOneWidget);
    await tester.tap(find.text('Belanja + Pakaian'));
    await tester.pumpAndSettle();
    expect(find.text('Pakaian'), findsOneWidget);
    expect(find.text('Rp 240.000'), findsOneWidget);
  });

  testWidgets('a household without a budget is led to make one', (
    tester,
  ) async {
    final fake = fakeAuth(withStoredToken: true)
      ..backend.customCategories.add({
        'id': 'food',
        'name': 'Makan',
        'category_type': 'expense',
        'transaction_count': 0,
      });
    await _open(tester, fake, BudgetScreen(auth: fake.repository));
    await tester.tap(find.text('Buat anggaran'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('budget-limit')), '12000000');
    await tester.enterText(
      find.byKey(const ValueKey('budget-pot-Lain-lain')),
      '1200000',
    );
    await tester.tap(find.text('Tambah pos'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('budget-pot-name')), 'Makan');
    await tester.tap(find.widgetWithText(FilterChip, 'Makan'));
    await tester.tap(find.text('Target'));
    await tester.tap(find.text('Selesai'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.enterText(
      find.byKey(const ValueKey('budget-pot-Makan')),
      '10900000',
    );
    await tester.pump();
    expect(find.text('Lebih Rp 100.000 dari batas'), findsOneWidget);
    await tester.tap(find.text('Simpan anggaran'));
    await tester.pumpAndSettle();
    expect(fake.backend.savedBudget, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('budget-pot-Makan')),
      '10800000',
    );
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('budget-pot-Lain-lain')))
          .focusNode!
          .hasFocus,
      isTrue,
    );
    expect(find.text('Semua sudah dibagi'), findsOneWidget);
    await tester.tap(find.text('Simpan anggaran'));
    await tester.pumpAndSettle();

    final saved = fake.backend.savedBudget!;
    expect(saved['version'], 0);
    expect(saved['monthly_limit_atomic'], 12000000);
    expect(saved['pots'], [
      {
        'id': null,
        'name': 'Makan',
        'limit_atomic': 10800000,
        'kind': 'goal',
        'is_catch_all': false,
        'category_ids': ['food'],
      },
      {
        'id': null,
        'name': 'Lain-lain',
        'limit_atomic': 1200000,
        'kind': 'daily',
        'is_catch_all': true,
        'category_ids': <String>[],
      },
    ]);
    expect(find.byType(BudgetEditorScreen), findsNothing);
  });

  testWidgets('editing keeps pots and says when someone else saved first', (
    tester,
  ) async {
    final fake = _household();
    await _open(tester, fake, BudgetScreen(auth: fake.repository));
    await tester.tap(find.text('Ubah'));
    await tester.pumpAndSettle();
    fake.backend.failBudgetWithCode = 'budget_changed';
    await tester.enterText(
      find.byKey(const ValueKey('budget-pot-Makan')),
      '2900000',
    );
    await tester.tap(find.text('Simpan anggaran'));
    await tester.pumpAndSettle();
    expect(find.textContaining('diubah anggota lain'), findsOneWidget);

    fake.backend.failBudgetWithCode = null;
    await tester.tap(find.text('Simpan anggaran'));
    await tester.pumpAndSettle();
    final pots = fake.backend.savedBudget!['pots'] as List;
    final original = (fixture('budget')['plan'] as Map)['pots'] as List;
    expect(
      [for (final pot in pots) (pot as Map)['id']],
      [for (final pot in original) (pot as Map)['id']],
    );
    expect((pots.first as Map)['limit_atomic'], 2900000);
    expect((pots.last as Map)['category_ids'], isEmpty);
  });

  testWidgets('leaving the editor with changes asks first', (tester) async {
    final fake = _household();
    await _open(tester, fake, BudgetScreen(auth: fake.repository));
    await tester.tap(find.text('Ubah'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('budget-limit')), '13000000');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Buang perubahan?'), findsOneWidget);
    await tester.tap(find.text('Buang'));
    await tester.pumpAndSettle();
    expect(find.byType(BudgetEditorScreen), findsNothing);
    expect(fake.backend.savedBudget, isNull);
  });

  testWidgets('the review reads as good, wrong, and next', (tester) async {
    final fake = _household();
    await _open(
      tester,
      fake,
      WeeklyReviewScreen(auth: fake.repository, week: DateTime(2026, 12, 16)),
      size: const Size(411, 4000),
    );
    expect(fake.backend.requestedWeeks, ['2026-12-16']);
    expect(find.text('Yang berjalan baik'), findsOneWidget);
    expect(find.text('Belanja + Pakaian lewat batas Des'), findsOneWidget);
    expect(find.text('Sedekah masih kurang Rp\u00a0650.000'), findsOneWidget);
    expect(find.text('16 Des 2026: Rp 1.020.000'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('14 Des 2026, Rp 185.000'));
    await tester.pumpAndSettle();
    expect(find.text('14 Des 2026: Rp 185.000'), findsOneWidget);

    await tester.tap(find.byTooltip('Minggu sebelumnya'));
    await tester.pumpAndSettle();
    expect(fake.backend.requestedWeeks.last, '2026-12-07');
  });

  testWidgets('the review exports as PDF and CSV', (tester) async {
    final fake = _household();
    final shared = <(String, String, List<int>)>[];
    await _open(
      tester,
      fake,
      WeeklyReviewScreen(
        auth: fake.repository,
        week: DateTime(2026, 12, 16),
        share: (name, type, bytes) async => shared.add((name, type, bytes)),
      ),
    );
    for (final format in ['PDF', 'CSV']) {
      await tester.tap(find.byTooltip('Ekspor laporan'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text(format));
        await tester.pump(const Duration(seconds: 1));
        for (var i = 0; i < 100; i++) {
          if (shared.isNotEmpty &&
              shared.last.$1.endsWith(format.toLowerCase())) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
    }
    expect(shared.map((file) => (file.$1, file.$2)), [
      ('rumpun-evaluasi-2026-12-14.pdf', 'application/pdf'),
      ('rumpun-evaluasi-2026-12-14.csv', 'text/csv'),
    ]);
    expect(ascii.decode(shared.first.$3.take(5).toList()), '%PDF-');
    final out = Platform.environment['RUMPUN_SHOTS'];
    if (out != null) File('$out/week.pdf').writeAsBytesSync(shared.first.$3);
  });

  test('the CSV keeps numbers plain and disarms formulas', () {
    final json = fixture('budget_week');
    ((json['top_transactions'] as List).first as Map)['description'] =
        '=HYPERLINK("http://x", "klik")';
    final csv = utf8.decode(weeklyReviewCsv(WeeklyReview.fromJson(json)));
    expect(csv, contains('"\'=HYPERLINK(""http://x"", ""klik"")"'));
    expect(csv, contains('Belanja + Pakaian,1020000,'));
    expect(csv, contains('"Listrik, air, internet",0,'));
  });

  test('each notification opens the screen it is about', () {
    expect(notificationTarget({'kind': 'budget_alert'}).name, '/budget');
    expect(
      notificationTarget({'kind': 'weekly_budget', 'week_start': '2026-12-14'}),
      (name: '/budget-week', arguments: DateTime(2026, 12, 14)),
    );
    expect(notificationTarget({'kind': 'bill_due'}).name, '/bills');
    expect(notificationTarget({'kind': 'candidate_review'}).name, '/review');
    expect(notificationTarget({'kind': 'location_arrival'}).name, '/location');
    expect(notificationTarget({'kind': 'list_items', 'list_id': 'x'}), (
      name: '/lists',
      arguments: 'x',
    ));
  });

  testWidgets('home and overview lead to the budget and hide its amounts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _household();
    await tester.pumpWidget(RumpunApp(auth: fake.repository));
    await tester.pumpAndSettle();
    expect(find.text('Rp 6.585.000'), findsOneWidget);
    await tester.tap(find.byTooltip('Sembunyikan jumlah'));
    await tester.pumpAndSettle();
    expect(find.text('Rp 6.585.000'), findsNothing);
    await tester.tap(find.text('Sisa anggaran bulan ini'));
    await tester.pumpAndSettle();
    expect(find.byType(BudgetScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Keuangan'));
    await tester.pumpAndSettle();
    final review = find.text('Evaluasi mingguan');
    await tester.ensureVisible(review);
    await tester.pumpAndSettle();
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.byType(WeeklyReviewScreen), findsOneWidget);
  });

  testWidgets('a failed review can be retried', (tester) async {
    final fake = _household()..backend.failBudgetWithCode = 'internal_error';
    await _open(
      tester,
      fake,
      WeeklyReviewScreen(auth: fake.repository),
      size: const Size(411, 1600),
    );
    expect(find.text('Evaluasi belum dapat dimuat'), findsOneWidget);
    fake.backend.failBudgetWithCode = null;
    await tester.tap(find.text('Coba lagi'));
    await tester.pumpAndSettle();
    expect(find.text('Yang meleset'), findsOneWidget);
  });

  for (final (size, scale) in const [
    (Size(320, 568), 1.0),
    (Size(320, 568), 1.6),
    (Size(411, 891), 2.0),
  ]) {
    testWidgets('fits ${size.width.toInt()}px at ${scale}x text', (
      tester,
    ) async {
      final fake = _household();
      final budget = BudgetOverview.fromJson(fixture('budget'));
      for (final screen in [
        BudgetScreen(auth: fake.repository),
        BudgetEditorScreen(auth: fake.repository, budget: budget),
        WeeklyReviewScreen(auth: fake.repository),
        Scaffold(
          body: ListView(
            children: [
              BudgetSummaryCard(budget: budget, onOpen: () {}, onReview: () {}),
              BudgetLine(budget: budget, onOpen: () {}),
            ],
          ),
        ),
      ]) {
        await _open(tester, fake, screen, size: size, textScale: scale);
        await tester.drag(find.byType(ListView).first, const Offset(0, -3000));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  }

  // Renders for a person to look at: RUMPUN_SHOTS=/some/dir flutter test ...
  final shots = Platform.environment['RUMPUN_SHOTS'];
  testWidgets('screenshots', (tester) async {
    await tester.runAsync(_loadFonts);
    final fake = _household();
    final budget = BudgetOverview.fromJson(fixture('budget'));
    for (final (name, screen, size) in [
      ('budget', BudgetScreen(auth: fake.repository), const Size(411, 1250)),
      (
        'editor',
        BudgetEditorScreen(auth: fake.repository, budget: budget),
        const Size(411, 1150),
      ),
      (
        'week',
        WeeklyReviewScreen(auth: fake.repository),
        const Size(411, 2350),
      ),
      (
        'card',
        Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              BudgetSummaryCard(budget: budget, onOpen: () {}, onReview: () {}),
              const SizedBox(height: 20),
              BudgetLine(budget: budget, onOpen: () {}),
            ],
          ),
        ),
        const Size(411, 400),
      ),
    ]) {
      await _open(tester, fake, screen, size: size);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$shots/$name.png'),
      );
    }
  }, skip: shots == null);
}
