import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_image_search/screens/steganography_lab_screen.dart';

void main() {
  test('LsbStegoDemoHelper embeds and extracts custom messages cleanly', () {
    final sample = LsbStegoDemoHelper.createSampleBmp();
    expect(sample[0], 0x42); // 'B'
    expect(sample[1], 0x4D); // 'M'

    final embedded =
        LsbStegoDemoHelper.embedMessage(sample, 'Secret code 9876');
    expect(embedded.stegoBytes.length, sample.length);

    final revealed = LsbStegoDemoHelper.extractMessage(embedded.stegoBytes);
    expect(revealed, 'Secret code 9876');
  });

  testWidgets('SteganographyLabScreen renders clean PNG decrypt UI',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SteganographyLabScreen(),
      ),
    );

    expect(find.text('Steganography Lab'), findsOneWidget);
    expect(find.text('Pick Encrypted Image (PNG / JPG / JPEG)'), findsOneWidget);
    expect(find.text('Hide Message in Sample Image'), findsNothing);
    expect(find.text('Hello, teacher!'), findsNothing);
  });
}
