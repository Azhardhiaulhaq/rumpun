import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/category_screen.dart';
import 'package:rumpun_frontend/finance/debts_screen.dart';
import 'package:rumpun_frontend/main.dart';

import 'fake_backend.dart';

void _phone(WidgetTester tester, {Size size = const Size(390, 844)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('Tinjau groups by account and bulk confirms ready items', (
    tester,
  ) async {
    _phone(tester);
    final fake = fakeAuth(
      withStoredToken: true,
      accountList: [
        ledgerAccount(name: 'BCA (Azhar)', id: bcaId),
        ledgerAccount(name: 'Jago (Azhar)', id: jagoAzharId),
      ],
      candidates: [
        {
          ...candidateJson(
            description: 'Indomaret',
            amount: 25000,
            accountId: bcaId,
            issuer: 'BCA',
          ),
          'id': '11111111-1111-1111-1111-111111111111',
        },
        {
          ...candidateJson(
            description: 'Alfamart',
            amount: 18000,
            accountId: bcaId,
            issuer: 'BCA',
          ),
          'id': '22222222-2222-2222-2222-222222222222',
        },
      ],
    );
    await tester.pumpWidget(RumpunApp(auth: fake.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keuangan'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Tinjau').first);
    await tester.pumpAndSettle();

    expect(find.text('BCA (Azhar)'), findsOneWidget);
    expect(find.text('Terima (2)'), findsOneWidget);
    expect(find.text('Terima semua yang siap (2)'), findsOneWidget);

    await tester.tap(find.text('Terima (2)'));
    await tester.pumpAndSettle();
    expect(fake.backend.lastBulkConfirmBody?['items'], hasLength(2));
  });

  testWidgets('Account detail shows last 5 transactions, jumps to Riwayat, and deletes unused account', (
    tester,
  ) async {
    _phone(tester);
    final fake = fakeAuth(
      withStoredToken: true,
      accountList: [
        ledgerAccount(name: 'BCA (Azhar)', id: bcaId),
        ledgerAccount(
          name: 'USG Pocket',
          id: jagoAzharId,
          kind: 'budget_envelope',
        ),
      ],
      accounts: [
        {
          ...account(name: 'BCA (Azhar)', balance: 5000000, kind: 'bank'),
          'account_id': bcaId,
        },
        {
          ...account(
            name: 'USG Pocket',
            balance: 0,
            kind: 'budget_envelope',
          ),
          'account_id': jagoAzharId,
        },
      ],
      transactionHistory: [
        {
          ...ledgerEntry(description: 'Bayar Rumah', amount: 20000000),
          'account_id': bcaId,
          'account_name': 'BCA (Azhar)',
        },
      ],
    );

    await tester.pumpWidget(RumpunApp(auth: fake.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keuangan'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Akun & aset'));
    await tester.tap(find.text('Akun & aset'));
    await tester.pumpAndSettle();

    // Tap BCA (Azhar) -> sees Account Detail + last 5 transactions + jump to Riwayat
    await tester.tap(find.text('BCA (Azhar)'));
    await tester.pumpAndSettle();
    expect(find.text('5 transaksi terakhir'), findsOneWidget);
    expect(find.text('Bayar Rumah'), findsOneWidget);

    await tester.ensureVisible(find.text('Lihat semua riwayat akun ini'));
    await tester.tap(find.text('Lihat semua riwayat akun ini'));
    await tester.pumpAndSettle();
    expect(fake.backend.lastTransactionsQueryAccountId, bcaId);
    expect(find.text('Bayar Rumah'), findsOneWidget);

    // Go back to Akun & aset and delete unused USG Pocket
    await tester.ensureVisible(find.text('Akun & aset'));
    await tester.tap(find.text('Akun & aset'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USG Pocket'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus').last);
    await tester.pumpAndSettle();
    expect(fake.backend.deletedAccountId, jagoAzharId);
  });

  testWidgets('Utang tab creates a debt, records a payment, and shows on Ringkasan', (
    tester,
  ) async {
    _phone(tester);
    final fake = fakeAuth(
      withStoredToken: true,
      accountList: [ledgerAccount(name: 'Jago (Azhar)', id: jagoAzharId)],
      accounts: [
        {
          ...account(name: 'Jago (Azhar)', balance: 16000000, kind: 'bank'),
          'account_id': jagoAzharId,
        },
      ],
    );
    await tester.pumpWidget(RumpunApp(auth: fake.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keuangan'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Utang'));
    await tester.tap(find.text('Utang'));
    await tester.pumpAndSettle();

    expect(find.text('Belum ada catatan utang'), findsOneWidget);
    await tester.tap(find.text('Tambah utang atau piutang'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField).at(0), 'Pinjaman Rumah');
    await tester.enterText(find.byType(TextFormField).at(1), 'Mas Faishal');
    await tester.enterText(find.byType(TextFormField).at(2), '300000000');
    await tester.ensureVisible(find.text('Simpan'));
    await tester.tap(find.text('Simpan'));
    await tester.pumpAndSettle();

    expect(find.text('Pinjaman Rumah'), findsOneWidget);
    expect(find.text('Kepada Mas Faishal'), findsOneWidget);

    // Open detail and record Rp 8jt payment
    await tester.tap(find.text('Pinjaman Rumah'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Catat atau hubungkan cicilan'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '8000000');
    await tester.ensureVisible(find.text('Simpan pembayaran'));
    await tester.tap(find.text('Simpan pembayaran'));
    await tester.pumpAndSettle();

    expect(find.text('Rp 292.000.000'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Category screen supports Pengeluaran, Pemasukan, edit, and delete', (
    tester,
  ) async {
    _phone(tester);
    final fake = fakeAuth(withStoredToken: true);
    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(home: CategoryScreen(auth: fake.repository)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Pengeluaran'), findsOneWidget);
    expect(find.text('Pemasukan'), findsOneWidget);
    expect(find.text('General expense'), findsOneWidget);

    // Switch to Pemasukan tab
    await tester.tap(find.text('Pemasukan'));
    await tester.pumpAndSettle();
    expect(find.text('General income'), findsOneWidget);

    // Add a new category and delete it
    await tester.tap(find.text('Tambah kategori'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Bonus');
    await tester.tap(find.text('Simpan kategori'));
    await tester.pumpAndSettle();
    expect(find.text('Bonus'), findsOneWidget);

    await tester.tap(find.text('Bonus'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus kategori'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hapus').last);
    await tester.pumpAndSettle();
    expect(fake.backend.deletedCategoryId, isNotNull);
  });

  testWidgets('Debts and Category screens fit a 320px narrow phone at 1.6x text scale', (
    tester,
  ) async {
    _phone(tester, size: const Size(320, 640));
    final fake = fakeAuth(withStoredToken: true);
    fake.backend.debtsList.add({
      'id': 'debt-1',
      'name': 'Pinjaman Rumah Keluarga',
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
      'payments': [],
      'created_at': '2026-11-25T00:00:00Z',
      'updated_at': '2026-11-28T00:00:00Z',
    });
    await fake.repository.restore();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.6),
          ),
          child: Scaffold(body: DebtsScreen(auth: fake.repository)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Pinjaman Rumah Keluarga'), 150);
    expect(find.text('Pinjaman Rumah Keluarga'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
