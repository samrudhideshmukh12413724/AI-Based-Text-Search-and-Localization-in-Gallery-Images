import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_image_search/screens/steganography_lab_screen.dart';

void main() {
  test('LsbStegoDemoHelper embeds and extracts "Hello, teacher!" cleanly', () {
    final sample = LsbStegoDemoHelper.createSampleBmp();
    expect(sample[0], 0x42); // 'B'
    expect(sample[1], 0x4D); // 'M'

    final embedded =
        LsbStegoDemoHelper.embedMessage(sample, 'Hello, teacher!');
    expect(embedded.stegoBytes.length, sample.length);
    expect(embedded.bitsUsed, 'Hello, teacher!'.length * 8 + 8);

    final revealed = LsbStegoDemoHelper.extractMessage(embedded.stegoBytes);
    expect(revealed, 'Hello, teacher!');
  });

  testWidgets('SteganographyLabScreen embeds and reveals message in UI',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SteganographyLabScreen(),
      ),
    );

    expect(find.text('Steganography Lab'), findsOneWidget);
    expect(find.textContaining('OCR reads visible text'), findsOneWidget);

    await tester.ensureVisible(find.text('Encrypted Sample'));
    await tester.tap(find.text('Encrypted Sample'));
    await tester.pumpAndSettle();
    expect(find.text('Secret: Hello, teacher!'), findsOneWidget);

    await tester.ensureVisible(find.text('Hide Message in Sample Image'));
    await tester.tap(find.text('Hide Message in Sample Image'));
    await tester.pumpAndSettle();

    expect(find.textContaining('LSB bits modified:'), findsOneWidget);

    await tester.ensureVisible(find.text('Reveal Hidden Message'));
    await tester.tap(find.text('Reveal Hidden Message'));
    await tester.pumpAndSettle();

    expect(find.text('Revealed LSB Message:'), findsOneWidget);
    expect(find.text('Hello, teacher!'), findsWidgets);
  });
}
