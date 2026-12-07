import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/auth_screen.dart';
import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/screens/main_shell.dart';
import 'package:ai_image_search/screens/search_tab.dart';
import 'package:ai_image_search/screens/vault_tab.dart';
import 'package:ai_image_search/services/api_service.dart';
import 'package:ai_image_search/widgets/connection_error_view.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'doculens_custom_ip': 'http://127.0.0.1:8000',
    });
    FlutterSecureStorage.setMockInitialValues({
      'doculens_auth_jwt': 'valid.phase2d6.jwt',
    });
    await ApiService.resetStateForTesting();
    ApiService.allowCustomUrlForTesting = true;
    await ApiService.init();
  });

  tearDown(() async {
    ApiService.testHttpClient = null;
    await ApiService.resetStateForTesting();
  });

  testWidgets(
      'Phase 2D.6 — Complete MainShell E2E flow across Home, Search, Detail, Vault, and Settings',
      (tester) async {
    int searchRequests = 0;
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/health') {
        return http.Response(jsonEncode({'status': 'ok'}), 200);
      }
      if (req.url.path == '/auth/me') {
        return http.Response(
            jsonEncode({'id': 1, 'username': 'e2e_alice', 'is_admin': false}),
            200);
      }
      if (req.url.path == '/images') {
        return http.Response(
          jsonEncode([
            {
              'id': 101,
              'image_name': 'loc_invoice_verify.png',
              'image_url': '/uploads/loc_invoice_verify.png',
              'extracted_text':
                  'VERIFIED TAX INVOICE 9021 EXAMINATION DATE 24 NOV 2026',
              'category': 'Financial',
              'file_size_bytes': 14200,
              'image_width': 800,
              'image_height': 500,
              'file_format': 'PNG',
              'primary_date': '2026-11-24',
              'entities': {
                'amounts': ['9021'],
                'dates': ['24 NOV 2026']
              },
              'ocr_visual_boxes': [
                {
                  'label': 'OCR Text: EXAMINATION',
                  'type': 'text_highlight',
                  'text': 'EXAMINATION',
                  'bbox': {'x': 60, 'y': 180, 'width': 150, 'height': 24},
                  'normalized_bbox': {
                    'x': 0.075,
                    'y': 0.36,
                    'width': 0.1875,
                    'height': 0.048
                  },
                }
              ],
            }
          ]),
          200,
        );
      }
      if (req.url.path == '/search') {
        searchRequests += 1;
        return http.Response(
          jsonEncode({
            'query': 'EXAMINATION DATE',
            'search_type': 'hybrid',
            'count': 1,
            'total_matches': 1,
            'message': 'Found 1 relevant document(s).',
            'results': [
              {
                'id': 101,
                'image_name': 'loc_invoice_verify.png',
                'image_url': '/uploads/loc_invoice_verify.png',
                'matched_text':
                    'VERIFIED TAX INVOICE 9021 EXAMINATION DATE 24 NOV 2026',
                'preview_snippet': 'EXAMINATION DATE 24 NOV 2026',
                'similarity_score': 0.94,
                'search_type': 'multimodal',
                'highlight_terms': ['EXAMINATION', 'DATE'],
                'file_size_bytes': 14200,
                'primary_date': '2026-11-24',
                'image_width': 800,
                'image_height': 500,
                'entities': {
                  'dates': ['24 NOV 2026']
                },
                'visual_objects': [
                  {
                    'label': 'Text Match: EXAMINATION DATE',
                    'type': 'text_highlight',
                    'text': 'EXAMINATION DATE',
                    'bbox': {'x': 60, 'y': 180, 'width': 240, 'height': 24},
                    'normalized_bbox': {
                      'x': 0.075,
                      'y': 0.36,
                      'width': 0.3,
                      'height': 0.048
                    },
                  }
                ],
              }
            ],
          }),
          200,
        );
      }
      return http.Response('Not Found', 404);
    });

    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await tester.pumpAndSettle();

    // Home/Dashboard displays loaded document
    expect(find.text('loc_invoice_verify.png'), findsOneWidget);

    // Navigate to Search tab
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    // Empty query should NOT trigger backend /search
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(searchRequests, 0);

    // Valid query triggers /search and renders result
    await tester.enterText(find.byType(TextField).first, 'EXAMINATION DATE');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(searchRequests, 1);
    expect(find.textContaining('loc_invoice_verify.png'), findsWidgets);

    // Navigate to Vault tab
    await tester.tap(find.text('Vault'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Vault'), findsWidgets);

    // Navigate to Settings tab and verify accurate runtime labels
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('EasyOCR (en/hi/mr) + OpenCV Adaptive Dewarp'),
        findsOneWidget);
  });

  testWidgets(
      'Phase 2D.6 — Error handling: timeout on SearchTab, network failure and 401 on VaultTab, missing image fallback on Detail',
      (tester) async {
    // 1. TimeoutException on SearchTab
    ApiService.testHttpClient = MockClient((req) async {
      throw TimeoutException('Request timed out');
    });

    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: SearchTab())));
    await tester.enterText(find.byType(TextField).first, 'timeout test');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionErrorView), findsOneWidget);

    // 2. SocketException on VaultTab -> ConnectionErrorView
    ApiService.testHttpClient = MockClient((req) async {
      throw const SocketException('Connection refused');
    });
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: VaultTab())));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionErrorView), findsOneWidget);

    // 3. 401 Unauthorized on VaultTab -> redirects to AuthScreen
    ApiService.testHttpClient = MockClient((req) async {
      return http.Response(
          jsonEncode({'detail': 'Invalid or expired token'}), 401);
    });
    await tester.pumpWidget(const MaterialApp(home: VaultTab()));
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsOneWidget);

    // 4. DocumentDetailScreen renders broken image fallback gracefully without crashing
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      const MaterialApp(
        home: DocumentDetailScreen(
          title: 'missing_file.jpg',
          imageUrl: '',
          extractedText: 'Sample text',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.insert_drive_file_outlined), findsOneWidget);
  });
}
