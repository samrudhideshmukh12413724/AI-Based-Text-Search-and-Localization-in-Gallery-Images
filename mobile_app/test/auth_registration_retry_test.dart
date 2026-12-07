import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/auth_screen.dart';
import 'package:ai_image_search/services/api_service.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await ApiService.resetStateForTesting();
    ApiService.allowCustomUrlForTesting = true;
  });

  tearDown(() async {
    ApiService.testHttpClient = null;
    await ApiService.resetStateForTesting();
  });

  testWidgets(
      'existing registration retries sign-in instead of stopping at duplicate error',
      (tester) async {
    final requestPaths = <String>[];
    ApiService.testHttpClient = MockClient((request) async {
      requestPaths.add(request.url.path);
      if (request.url.path == '/health') {
        return http.Response(jsonEncode({'status': 'ok'}), 200);
      }
      if (request.url.path == '/auth/register') {
        return http.Response(
          jsonEncode({'detail': 'Username already registered'}),
          400,
        );
      }
      if (request.url.path == '/auth/login') {
        expect(jsonDecode(request.body), {
          'username': 'retry_user',
          'password': 'test-password',
        });
        return http.Response(
          jsonEncode({
            'access_token': 'test.jwt',
            'token_type': 'bearer',
            'username': 'retry_user',
            'user_id': 7,
            'is_admin': false,
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));
    await tester.pumpAndSettle();
    final modeToggle = find.text('Create Account');
    await tester.ensureVisible(modeToggle);
    await tester.tap(modeToggle);
    await tester.pumpAndSettle();
    final usernameField = find.byType(TextField).at(0);
    await tester.ensureVisible(usernameField);
    await tester.enterText(usernameField, 'retry_user');
    final passwordField = find.byType(TextField).at(1);
    await tester.ensureVisible(passwordField);
    await tester.enterText(passwordField, 'test-password');
    final submit = find.widgetWithText(ElevatedButton, 'Create Account');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(requestPaths, contains('/auth/register'));
    expect(requestPaths, contains('/auth/login'));
    expect(ApiService.currentUsername, 'retry_user');
  });
}
