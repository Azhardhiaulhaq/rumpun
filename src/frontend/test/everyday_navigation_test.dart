import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/finance/finance_navigation.dart';
import 'package:rumpun_frontend/lists/lists_screen.dart';
import 'package:rumpun_frontend/main.dart';

import 'fake_backend.dart';

void _phone(WidgetTester tester, Size size, double scale) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    for (final f in ['NotoSans', 'NotoSerif']) {
      await (FontLoader(f)
            ..addFont(rootBundle.load('assets/fonts/$f-Regular.ttf'))
            ..addFont(rootBundle.load('assets/fonts/$f-Bold.ttf')))
          .load();
    }
  });
  for (final (size, scale) in [
    (const Size(411, 891), 1.0),
    (const Size(320, 640), 1.3),
  ]) {
    testWidgets('everyday actions and finance navigation fit $size at $scale', (
      tester,
    ) async {
      _phone(tester, size, scale);
      final fake = fakeAuth(
        withStoredToken: true,
        accounts: [account(name: 'BCA', balance: 12480000)],
        accountList: [ledgerAccount(name: 'BCA', id: bcaId)],
        candidates: [
          candidateJson(description: 'Pasar', amount: 47000, accountId: bcaId),
        ],
      );
      fake.backend.lists.add({
        'id': '1',
        'name': 'Pasar Minggu',
        'kind': 'checklist',
        'icon': 'basket',
        'tint': 'sage',
        'version': 1,
        'body': '',
        'created_by': signedInName,
        'items': [
          {
            'id': 'i',
            'client_id': 'i',
            'text': 'Telur',
            'checked': false,
            'added_by': signedInName,
          },
        ],
      });
      fake.backend.billsList.add({
        'id': 'bill-1',
        'name': 'Listrik PLN',
        'amount_atomic': 450000,
        'currency': 'IDR',
        'minor_unit': 0,
        'due_day': 10,
        'due_date': '2026-12-10',
        'days_until_due': 2,
        'is_overdue': false,
        'is_paid': false,
        'period_month': '2026-12',
        'account_id': bcaId,
        'account_name': 'BCA (Azhar)',
        'remind_days_before': 2,
        'is_active': true,
      });
      await tester.pumpWidget(RumpunApp(auth: fake.repository));
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).hitTestable());
        await tester.pumpAndSettle();
      }

      final semantics = tester.ensureSemantics();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      semantics.dispose();
      for (final label in [
        'Catat uang',
        'Tinjau 1 usulan',
        '1 tagihan tersisa',
        'Pasar Minggu',
        'Sisa bulan ini',
      ]) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byTooltip('Sembunyikan jumlah'));
      await tester.pumpAndSettle();
      expect(find.text('Rp 7.500.000'), findsNothing);
      await tester.tap(find.byTooltip('Tampilkan jumlah'));
      await tester.pumpAndSettle();
      expect(find.text('Rp 7.500.000'), findsOneWidget);
      await tap('1 tagihan tersisa');
      await tap('Bayar');
      expect(fake.backend.billsList.single['is_paid'], isTrue);
      await tap('Beranda');
      expect(find.text('1 tagihan tersisa'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tap('Pasar Minggu');
      await tap('Telur');
      expect(fake.backend.pantry.single['name'], 'Telur');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap('Beranda');
      expect(find.text('Belanjaan beres'), findsOneWidget);
      await tap('Tinjau 1 usulan');
      expect(find.text('Pasar'), findsOneWidget);
      for (final label in FinanceNavigation.labels) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      await tap('Ringkasan');
      expect(find.text('Catat uang'), findsNothing);
      expect(find.text('Catat').hitTestable(), findsOneWidget);
      final overview = find
          .descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(overview, const Offset(0, -95));
      await tester.pumpAndSettle();
      final offset = tester.state<ScrollableState>(overview).position.pixels;
      expect(offset, greaterThan(0));
      await tap('Riwayat');
      await tap('Ringkasan');
      expect(
        tester.state<ScrollableState>(overview).position.pixels,
        closeTo(offset, 1),
      );
      await tap('Riwayat');
      await tester.enterText(find.byType(TextField), 'pisang');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      await tap('Akun & aset');
      await tap('Riwayat');
      expect(find.text('pisang'), findsOneWidget);
      await tap('Beranda');
      await tap('Keuangan');
      expect(find.text('pisang'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('three list sections are visible together with large text', (
    tester,
  ) async {
    _phone(tester, const Size(320, 640), 1.6);
    int? selected;
    const labels = ['Belanja', 'Dapur', 'Stok rumah'];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'NotoSans'),
        home: Scaffold(
          body: ListSegments(
            selected: 0,
            labels: labels,
            onSelect: (value) => selected = value,
          ),
        ),
      ),
    );
    for (final (i, label) in labels.indexed) {
      final target = find.text(label);
      expect(
        tester.getCenter(target).dy,
        closeTo(tester.getCenter(find.text('Dapur')).dy, 1),
      );
      await tester.tap(target);
      expect(selected, i);
    }
    expect(tester.takeException(), isNull);
  });
  testWidgets('ledger with data', (tester) async {
    _phone(tester, const Size(411, 891), 1);
    await tester.pumpWidget(
      RumpunApp(
        auth: fakeRepository(
          withStoredToken: true,
          accounts: [
            account(name: 'Tunai', balance: 1250000),
            account(name: 'Bank', balance: 8400000, kind: 'bank'),
          ],
          trendBuckets: [
            trendBucket(
              start: '2026-08-03',
              label: '3 Agu',
              spent: 812000,
              netWorth: 9100000,
            ),
            trendBucket(
              start: '2026-08-10',
              label: '10 Agu',
              spent: 1240000,
              netWorth: 9860000,
            ),
            trendBucket(
              start: '2026-08-17',
              label: '17 Agu',
              spent: 486000,
              netWorth: 9374000,
            ),
            trendBucket(
              start: '2026-08-24',
              label: '24 Agu',
              spent: 934500,
              netWorth: 9650000,
            ),
            trendBucket(
              start: '2026-08-31',
              label: '31 Agu',
              spent: 1105000,
              netWorth: 9204000,
            ),
            trendBucket(
              start: '2026-09-07',
              label: '7 Sep',
              spent: 623000,
              netWorth: 9650000,
            ),
            trendBucket(
              start: '2026-09-14',
              label: '14 Sep',
              spent: 194500,
              netWorth: 9650000,
              complete: false,
            ),
          ],
          trendChangeBps: 484,
          trendSpendChangeBps: -4365,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('golden/ledger.png'),
    );
  });

  testWidgets('review inbox', (tester) async {
    _phone(tester, const Size(411, 891), 1);
    final candidates = [
      candidateJson(description: 'Toko kebutuhan rumah', amount: 286500),
      candidateJson(
        description: 'Pembayaran layanan',
        amount: null,
        state: 'needs_input',
      ),
    ];
    for (final candidate in candidates) {
      (candidate['proposed'] as Map<String, dynamic>)['occurred_at'] =
          '2026-09-14T12:00:00Z';
    }
    await tester.pumpWidget(
      RumpunApp(
        auth: fakeRepository(withStoredToken: true, candidates: candidates),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keuangan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tinjau'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('golden/review.png'),
    );
  });
}
