import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/auth_screen.dart';
import 'package:ai_image_search/screens/search_tab.dart';
import 'package:ai_image_search/services/api_service.dart';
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
      'Phase 2D.3 — Visual AI filter queries /search/visual_region and renders visual summary',
      (tester) async {
    final requestedPaths = <String>[];
    ApiService.testHttpClient = MockClient((req) async {
      requestedPaths.add(req.url.path);
      if (req.url.path == '/search/visual_region') {
        return http.Response(
          jsonEncode({
            'query': 'golden retriever dog',
            'search_type': 'visual',
            'count': 1,
            'total_matches': 1,
            'message': 'Found 1 relevant visual region(s).',
            'results': [
              {
                'id': 77,
                'image_name': 'dog_park.jpg',
                'image_url': '/uploads/dog_park.jpg',
                'matched_text': '(no text detected)',
                'preview_snippet': '',
                'similarity_score': 0.289,
                'visual_similarity': 0.289,
                'search_type': 'visual',
                'has_visual_objects': true,
                'visual_summary': 'Matched golden retriever dog at Center',
                'visual_objects': [
                  {
                    'type': 'color_region',
                    'label': 'Visual Match: Center',
                    'location_desc': 'Center',
                    'bbox': {'x': 40, 'y': 50, 'width': 200, 'height': 180},
                    'normalized_bbox': {
                      'x': 0.1,
                      'y': 0.12,
                      'width': 0.5,
                      'height': 0.45
                    },
                    'confidence': 0.289,
                  },
                ],
                'file_size_bytes': 102400,
                'primary_date': '2026-12-05',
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

    await tester.tap(find.text('Visual AI'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'golden retriever dog');
    await tester.tap(find.byIcon(Icons.search_rounded).last);
    await tester.pumpAndSettle();

    expect(requestedPaths, contains('/search/visual_region'));
    expect(find.byType(SearchResultCard), findsOneWidget);
    expect(find.text('dog_park.jpg'), findsOneWidget);
    expect(find.text('VISUAL'), findsOneWidget);
    expect(find.text('CLIP 0.29'), findsOneWidget);
    expect(find.text('29%'), findsNothing);
    expect(
      find.textContaining('Matched golden retriever dog at Center',
          findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets(
      'Phase 2D.3 — Visual AI displays honest HTTP 503 error and redirects on HTTP 401',
      (tester) async {
    int callCount = 0;
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/search/visual_region') {
        callCount++;
        if (callCount == 1) {
          return http.Response(
            jsonEncode(
                {'detail': 'Visual search service error: CLIP unavailable'}),
            503,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(jsonEncode({'detail': 'Session expired'}), 401);
      }
      return http.Response('not found', 404);
    });

    await tester.pumpWidget(const MaterialApp(home: SearchTab()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Visual AI'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'red car');
    await tester.tap(find.byIcon(Icons.search_rounded).last);
    await tester.pumpAndSettle();

    expect(find.text('Search Error'), findsOneWidget);
    expect(find.textContaining('CLIP unavailable'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsOneWidget);
  });
}
