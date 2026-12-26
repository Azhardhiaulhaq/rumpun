import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/finance/review_inbox_screen.dart';
import 'package:rumpun_frontend/main.dart';

import 'fake_backend.dart';

void _phone(WidgetTester tester, {Size size = const Size(390, 844)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Map<String, dynamic> _debt({
  required String id,
  required String name,
  required String counterparty,
  String direction = 'payable',
  int remaining = 5000000,
}) => {
  'id': id,
  'name': name,
  'counterparty': counterparty,
  'direction': direction,
  'principal_atomic': 10000000,
  'paid_atomic': 10000000 - remaining,
  'remaining_atomic': remaining,
  'currency': 'IDR',
  'minor_unit': 0,
  'started_at': '2026-11-01T00:00:00Z',
  'status': 'active',
  'payment_count': 0,
  'payments': <Map<String, dynamic>>[],
  'created_at': '2026-11-01T00:00:00Z',
  'updated_at': '2026-11-01T00:00:00Z',
};

FakeAuth _fake({List<Map<String, dynamic>> candidates = const []}) {
  final fake = fakeAuth(
    withStoredToken: true,
    accountList: [
      ledgerAccount(name: 'BCA (Azhar)', id: bcaId),
      ledgerAccount(name: 'Jago (Azhar)', id: jagoAzharId),
    ],
    accounts: [
      {
        ...account(name: 'BCA (Azhar)', balance: 7000000, kind: 'bank'),
        'account_id': bcaId,
      },
      {
        ...account(name: 'Jago (Azhar)', balance: 0, kind: 'bank'),
        'account_id': jagoAzharId,
      },
    ],
    candidates: candidates,
  );
  fake.backend.debtsList
    ..add(
      _debt(
        id: 'debt-house',
        name: 'Pinjaman Rumah',
        counterparty: 'Mas Faishal',
      ),
    )
    ..add(
      _debt(
        id: 'debt-dina',
        name: 'Dipinjam Dina',
        counterparty: 'Dina',
        direction: 'receivable',
      ),
    );
  return fake;
}

Future<void> _openAccount(WidgetTester tester, FakeAuth fake) async {
  await tester.pumpWidget(RumpunApp(auth: fake.repository));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Keuangan'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Akun & aset'));
  await tester.tap(find.text('Akun & aset'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('BCA (Azhar)'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Account sheet pays a debt from that account', (tester) async {
    _phone(tester);
    final fake = _fake();
    await _openAccount(tester, fake);

    await tester.tap(find.text('Bayar utang'));
    await tester.pumpAndSettle();

    // The sheet opens on Pindah, already aimed at the payable debt.
    expect(find.text('Pinjaman Rumah'), findsOneWidget);
    expect(find.text('Dipinjam Dina'), findsNothing);
    await tester.enterText(find.byType(TextFormField).first, '2000000');
    await tester.pumpAndSettle();
    expect(
      find.text('Sisa utang ke Mas Faishal jadi Rp\u00A03.000.000.'),
      findsOneWidget,
    );

    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Bayar utang'),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Bayar utang'));
    await tester.pumpAndSettle();

    final body = fake.backend.lastDebtPaymentBody!;
    expect(body['account_id'], bcaId);
    expect(body['amount_atomic'], 2000000);
    final house = fake.backend.debtsList.firstWhere(
      (d) => d['id'] == 'debt-house',
    );
    expect(house['remaining_atomic'], 3000000);
  });

  testWidgets('Catat Pindah blocks paying more than the remaining debt', (
    tester,
  ) async {
    _phone(tester);
    final fake = _fake();
    await _openAccount(tester, fake);
    await tester.tap(find.widgetWithText(FilledButton, 'Catat').hitTestable());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Pindah'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jago (Azhar)').last);
    await tester.pumpAndSettle();
    // Debts are listed beside accounts in the destination picker.
    expect(find.text('Dipinjam Dina'), findsNothing);
    await tester.tap(find.text('Pinjaman Rumah'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField).first, '6000000');
    await tester.pumpAndSettle();
    expect(find.text('Melebihi sisa utang Rp\u00A05.000.000.'), findsOneWidget);
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Bayar utang'),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Bayar utang'));
    await tester.pumpAndSettle();
    expect(fake.backend.lastDebtPaymentBody, isNull);
  });

  testWidgets('Tinjau Pindah confirms straight into a payable debt', (
    tester,
  ) async {
    _phone(tester);
    final fake = _fake(
      candidates: [
        {
          ...candidateJson(
            description: 'Transfer Mas Faishal',
            amount: 1500000,
            accountId: bcaId,
            issuer: 'BCA',
          ),
          'id': '33333333-3333-3333-3333-333333333333',
          'recipient_name': 'Mas Faishal',
        },
      ],
    );
    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReviewInboxScreen(auth: fake.repository)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mas Faishal'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Pindah'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pilih akun atau utang'));
    await tester.pumpAndSettle();
    expect(find.text('Dipinjam Dina'), findsNothing);
    await tester.tap(find.text('Pinjaman Rumah'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Bayar utang ke Mas Faishal'), findsOneWidget);

    await tester.ensureVisible(find.text('Catat sekarang'));
    await tester.tap(find.text('Catat sekarang'));
    await tester.pumpAndSettle();

    final body = fake.backend.lastConfirmBody!;
    expect(body['transaction_type'], 'transfer');
    expect(body['debt_id'], 'debt-house');
    expect(body['destination_account_id'], isNull);
  });

  testWidgets('Tinjau Masuk only offers receivables', (tester) async {
    _phone(tester);
    final fake = _fake(
      candidates: [
        {
          ...candidateJson(
            description: 'Transfer dari Dina',
            amount: 500000,
            accountId: bcaId,
            issuer: 'BCA',
          ),
          'id': '44444444-4444-4444-4444-444444444444',
          'recipient_name': 'Dina',
        },
      ],
    );
    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReviewInboxScreen(auth: fake.repository)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dina'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Masuk'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Catat sebagai pelunasan piutang'));
    await tester.pumpAndSettle();
    expect(find.text('Dipinjam Dina (Dina)'), findsOneWidget);
    expect(find.text('Pinjaman Rumah (Mas Faishal)'), findsNothing);
  });
}
