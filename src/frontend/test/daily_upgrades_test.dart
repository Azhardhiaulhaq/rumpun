import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/finance/bills_screen.dart';
import 'package:rumpun_frontend/finance/debts_screen.dart';
import 'package:rumpun_frontend/finance/review_inbox_screen.dart';
import 'package:rumpun_frontend/household_home.dart';
import 'package:rumpun_frontend/ledger_screen.dart';

import 'fake_backend.dart';

void main() {
  testWidgets('Riwayat edits a transaction inline and shows summary strip', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = fakeAuth(
      withStoredToken: true,
      accounts: [
        {
          'account_id': 'acct-bca',
          'name': 'BCA (Azhar)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'balance_atomic': 10000000,
        },
      ],
      accountList: [
        {
          'id': 'acct-bca',
          'name': 'BCA (Azhar)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'visibility': 'household',
          'status': 'active',
          'is_pinned': true,
          'owner_label': 'Azhar',
        },
      ],
      transactionHistory: [
        {
          ...ledgerEntry(description: 'Makan siang', amount: 55000),
          'id': 'tx-1',
          'account_id': 'acct-bca',
        },
      ],
    );

    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LedgerScreen(auth: fake.repository, view: LedgerView.history),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Summary strip is visible
    expect(find.text('Masuk'), findsWidgets);
    expect(find.text('Keluar'), findsWidgets);
    expect(find.text('Selisih'), findsOneWidget);

    // Tap transaction row to open edit sheet
    await tester.tap(find.text('Makan siang'));
    await tester.pumpAndSettle();
    expect(find.text('Detail & ubah transaksi'), findsOneWidget);

    // Edit description and save
    final descField = find.widgetWithText(TextFormField, 'Makan siang');
    await tester.enterText(descField, 'Makan malam keluarga');
    await tester.ensureVisible(find.text('Simpan perubahan'));
    await tester.tap(find.text('Simpan perubahan'));
    await tester.pumpAndSettle();

    expect(
      fake.backend.lastTransactionUpdateBody?['description'],
      'Makan malam keluarga',
    );
    expect(find.text('Makan malam keluarga'), findsOneWidget);
  });

  testWidgets('Akun & aset displays Favorit section and owner filter pills', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = fakeAuth(
      withStoredToken: true,
      accounts: [
        {
          'account_id': 'acct-bca',
          'name': 'BCA (Azhar)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'balance_atomic': 5000000,
        },
        {
          'account_id': 'acct-jago',
          'name': 'Jago (Lita)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'balance_atomic': 3000000,
        },
      ],
      accountList: [
        {
          'id': 'acct-bca',
          'name': 'BCA (Azhar)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'visibility': 'household',
          'status': 'active',
          'is_pinned': true,
          'owner_label': 'Azhar',
        },
        {
          'id': 'acct-jago',
          'name': 'Jago (Lita)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'visibility': 'household',
          'status': 'active',
          'is_pinned': false,
          'owner_label': 'Lita',
        },
      ],
    );

    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LedgerScreen(auth: fake.repository, view: LedgerView.accounts),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Favorit (1)'), findsOneWidget);
    expect(find.text('Azhar'), findsOneWidget);
    expect(find.text('Lita'), findsOneWidget);

    await tester.tap(find.text('Lita'));
    await tester.pumpAndSettle();
    expect(find.text('Jago (Lita)'), findsOneWidget);
    expect(find.text('BCA (Azhar)'), findsNothing);
  });

  testWidgets('Tagihan rutin creates, pays, and undoes a monthly bill', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = fakeAuth(
      withStoredToken: true,
      accountList: [
        {
          'id': 'acct-bca',
          'name': 'BCA (Azhar)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'visibility': 'household',
          'status': 'active',
        },
      ],
    );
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
      'account_id': 'acct-bca',
      'account_name': 'BCA (Azhar)',
      'remind_days_before': 2,
      'is_active': true,
    });

    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DebtsScreen(auth: fake.repository, initialSubTab: 'bills'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Tagihan rutin'), findsOneWidget);
    expect(find.text('Listrik PLN'), findsOneWidget);
    expect(find.text('Bayar'), findsOneWidget);

    await tester.tap(find.text('Bayar'));
    await tester.pumpAndSettle();
    expect(find.text('Sudah dibayar (1)'), findsOneWidget);

    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(find.text('Belum dibayar (1)'), findsOneWidget);
  });

  testWidgets('Tinjau confirms a candidate directly as a debt payment', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = fakeAuth(
      withStoredToken: true,
      accountList: [
        {
          'id': 'acct-jago',
          'name': 'Jago (Azhar)',
          'kind': 'bank',
          'currency': 'IDR',
          'minor_unit': 0,
          'visibility': 'household',
          'status': 'active',
        },
      ],
      candidates: [
        {
          'id': 'cand-debt-1',
          'state': 'pending',
          'version': 1,
          'confidence_bps': 9500,
          'created_at': '2026-12-01T08:00:00Z',
          'issuer': 'Bank Jago',
          'recipient_name': 'Mas Faishal',
          'direction': 'expense',
          'learned_rule': true,
          'suggested_debt_id': 'debt-house',
          'suggested_fields': ['account_id'],
          'proposed': {
            'account_id': 'acct-jago',
            'amount_atomic': 8000000,
            'currency': 'IDR',
            'description': 'Transfer Mas Faishal',
            'occurred_at': '2026-12-01T08:00:00Z',
            'transaction_type': 'expense',
          },
        },
      ],
    );
    fake.backend.debtsList.add({
      'id': 'debt-house',
      'name': 'Pinjaman Rumah',
      'counterparty': 'Mas Faishal',
      'direction': 'payable',
      'principal_atomic': 300000000,
      'paid_atomic': 8000000,
      'remaining_atomic': 292000000,
      'currency': 'IDR',
      'minor_unit': 0,
      'started_at': '2026-11-25T00:00:00Z',
      'status': 'active',
      'payment_count': 1,
      'payments': <Map<String, dynamic>>[],
      'created_at': '2026-11-25T00:00:00Z',
      'updated_at': '2026-11-25T00:00:00Z',
    });

    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReviewInboxScreen(auth: fake.repository)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Mas Faishal'));
    await tester.pumpAndSettle();

    expect(find.text('Catat sebagai bayar utang / piutang'), findsOneWidget);
    await tester.ensureVisible(find.text('Catat sekarang'));
    await tester.tap(find.text('Catat sekarang'));
    await tester.pumpAndSettle();

    expect(fake.backend.lastConfirmBody?['debt_id'], 'debt-house');
  });

  testWidgets('Ringkasan cashflow and BillsScreen fit narrow 320px phone at 1.6x', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = fakeAuth(withStoredToken: true);
    fake.backend.billsList.add({
      'id': 'bill-narrow',
      'name': 'Internet Fiber Rumah Bulanan',
      'amount_atomic': 385000,
      'currency': 'IDR',
      'minor_unit': 0,
      'due_day': 15,
      'due_date': '2026-12-15',
      'days_until_due': 3,
      'is_overdue': false,
      'is_paid': false,
      'period_month': '2026-12',
      'remind_days_before': 2,
      'is_active': true,
    });

    final errors = <String>[];
    final prevHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add(details.toString());
    };
    addTearDown(() => FlutterError.onError = prevHandler);

    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.6),
          ),
          child: FinanceScreen(auth: fake.repository),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Ringkasan bulan'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    FlutterError.onError = prevHandler;
    expect(find.text('Ringkasan bulan'), findsOneWidget);
    expect(errors, isEmpty, reason: errors.join('\n---\n'));

    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.6),
          ),
          child: Scaffold(body: BillsScreen(repository: fake.repository)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
