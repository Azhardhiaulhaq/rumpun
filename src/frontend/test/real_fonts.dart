import 'dart:io';

import 'package:flutter/services.dart';

/// Loads the app's own fonts. The test default draws every letter as a full
/// square, so it cannot say whether real words fit a narrow phone.
Future<void> loadRealFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      final bytes = File(file).readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('NotoSans', [
    'assets/fonts/NotoSans-Regular.ttf',
    'assets/fonts/NotoSans-Bold.ttf',
  ]);
  await load('NotoSerif', [
    'assets/fonts/NotoSerif-Regular.ttf',
    'assets/fonts/NotoSerif-Bold.ttf',
  ]);
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
    'material_fonts/MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) await load('MaterialIcons', [icons.path]);
}
