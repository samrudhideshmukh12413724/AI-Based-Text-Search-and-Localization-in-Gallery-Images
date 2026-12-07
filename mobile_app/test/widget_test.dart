import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/main.dart';
import 'package:ai_image_search/services/api_service.dart';

void main() {
  testWidgets(
      'App loads DocuLens AI AuthScreen without hardcoded demo credentials',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await ApiService.resetStateForTesting();
    ApiService.allowCustomUrlForTesting = true;
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/health') {
        return http.Response(jsonEncode({'status': 'ok'}), 200);
      }
      return http.Response('Not found', 404);
    });

    await ApiService.init();
    await tester.pumpWidget(const AiImageSearchApp());
    await tester.pumpAndSettle();

    expect(find.text('DocuLens AI'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    expect(find.text('Continue as Guest'), findsOneWidget);
    expect(find.textContaining('admin123'), findsNothing);
    expect(find.textContaining('Demo Fill'), findsNothing);

    ApiService.testHttpClient = null;
  });
}
