import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rumpun_frontend/main.dart';

import 'fake_backend.dart';

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('splash mid-animation', (tester) async {
    _view(tester, const Size(390, 844));
    await tester.pumpWidget(RumpunApp(auth: fakeRepository()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 620));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('golden/splash_mid.png'),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('login at rest', (tester) async {
    _view(tester, const Size(390, 844));
    await tester.pumpWidget(RumpunApp(auth: fakeRepository()));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('golden/login.png'),
    );
  });

  testWidgets('login error on the narrowest phone', (tester) async {
    // The error note is the tallest the screen ever gets, so this is the
    // layout worth checking at 320px.
    _view(tester, const Size(320, 568));
    await tester.pumpWidget(
      RumpunApp(auth: fakeRepository(failWithCode: 'invalid_google_token')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Masuk dengan Google'));
    await tester.pumpAndSettle();

    expect(find.byType(AuthErrorNote), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('golden/login_error_320.png'),
    );
  });

  testWidgets('Gmail connection on a narrow phone', (tester) async {
    _view(tester, const Size(320, 568));
    await tester.pumpWidget(
      RumpunApp(auth: fakeRepository(withStoredToken: true)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Buka profil'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Hubungkan Gmail'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Hubungkan Gmail'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('golden/gmail_connect_320.png'),
    );
  });
}
