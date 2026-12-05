import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_image_search/screens/settings_tab.dart';

void main() {
  testWidgets('SettingsTab displays accurate runtime AI engine labels', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SettingsTab()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('EasyOCR (en/hi/mr) + OpenCV Adaptive Dewarp'), findsOneWidget);
    expect(find.text('OpenCV QR + CLIP ViT-B/32 Visual Engine'), findsOneWidget);
    expect(find.text('PNG LSB + Ed25519 Backend Verification'), findsOneWidget);

    // Ensure inaccurate legacy claims are absent
    expect(find.textContaining('PaddleOCR'), findsNothing);
    expect(find.textContaining('PyZbar'), findsNothing);
  });
}
