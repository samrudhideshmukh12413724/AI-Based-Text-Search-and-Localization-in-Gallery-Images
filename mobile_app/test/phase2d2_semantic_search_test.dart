import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/auth_screen.dart';
import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/screens/search_tab.dart';
import 'package:ai_image_search/services/api_service.dart';
import 'package:ai_image_search/widgets/connection_error_view.dart';
import 'package:ai_image_search/widgets/search_result_card.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'doculens_custom_ip': 'http://127.0.0.1:8000',
    });
    FlutterSecureStorage.setMockInitialValues({
      'doculens_auth_jwt': 'valid.test.jwt',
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
      'Phase 2D.2 — SearchTab displays semantic scores, ext, and real metadata in detail view',
      (tester) async {
    String? sentQuery;
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/search') {
        final payload = jsonDecode(req.body) as Map<String, dynamic>;
        sentQuery = payload['query']?.toString();
        return http.Response(
          jsonEncode({
            'query': sentQuery,
            'search_type': 'semantic',
            'count': 1,
            'total_matches': 1,
            'message': 'Found 1 relevant document(s).',
            'results': [
              {
                'id': 11,
                'image_name': 'doc05_medical_rx.png',
                'image_url': '/uploads/doc05_medical_rx.png',
                'matched_text':
                    'DR MEHTA CLINIC PRESCRIPTION PARACETAMOL 650MG',
                'preview_snippet':
                    'DR MEHTA CLINIC PRESCRIPTION PARACETAMOL 650MG',
                'similarity_score': 0.784,
                'search_type': 'semantic',
                'highlight_terms': ['prescription', 'tablet'],
                'file_size_bytes': 49152,
                'primary_date': '2025-07-15',
                'match_reason': 'Semantic concept match',
                'visual_objects': [],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });

    await tester.pumpWidget(const MaterialApp(home: SearchTab()));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.byType(TextField), 'pill dosage doctor instructions');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.search_rounded).last);
    await tester.pumpAndSettle();

    expect(sentQuery, 'pill dosage doctor instructions');
    expect(find.byType(SearchResultCard), findsOneWidget);
    expect(find.text('doc05_medical_rx.png'), findsOneWidget);
    expect(find.text('PNG'), findsOneWidget);
    expect(find.text('SEMANTIC'), findsOneWidget);
    expect(find.text('78%'), findsOneWidget);

    await tester.tap(find.byType(SearchResultCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final detailFinder = find.byType(DocumentDetailScreen);
    expect(detailFinder, findsOneWidget);
    final detail = tester.widget<DocumentDetailScreen>(detailFinder);
    expect(detail.fileSize, '48 KB');
    expect(detail.date, '2025-07-15');
  });

  testWidgets(
      'Phase 2D.2 — SearchTab distinguishes server HTTP 503 error from network outage',
      (tester) async {
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/search') {
        return http.Response(
          jsonEncode({
            'detail': 'Semantic search temporarily unavailable: index corrupt'
          }),
          503,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });

    await tester.pumpWidget(
      const MaterialApp(home: SearchTab(initialQuery: 'power usage invoice')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ConnectionErrorView), findsNothing);
    expect(find.text('Search Error'), findsOneWidget);
    expect(find.textContaining('Semantic search temporarily unavailable'),
        findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets(
      'Phase 2D.2 — SearchTab redirects to AuthScreen on HTTP 401 and shows empty message cleanly',
      (tester) async {
    int stage = 0;
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/search') {
        if (stage == 0) {
          stage = 1;
          return http.Response(
            jsonEncode({
              'query': 'astrophysics',
              'search_type': 'semantic',
              'count': 0,
              'total_matches': 0,
              'message': 'No relevant documents found.',
              'results': [],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(jsonEncode({'detail': 'Token expired'}), 401);
      }
      return http.Response('not found', 404);
    });

    await tester.pumpWidget(
      const MaterialApp(home: SearchTab(initialQuery: 'astrophysics')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SearchResultCard), findsNothing);
    expect(find.text('No relevant documents found.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'bank verification');
    await tester.tap(find.byIcon(Icons.search_rounded).last);
    await tester.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
  });
}
