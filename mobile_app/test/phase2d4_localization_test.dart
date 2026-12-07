import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/models/search_result.dart';
import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/screens/search_tab.dart';
import 'package:ai_image_search/services/api_service.dart';
import 'package:ai_image_search/widgets/bounding_box_painter.dart';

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

  test(
      'Phase 2D.4 — BoxFit.contain projects boxes accurately across portrait, landscape, square, and screen resizes',
      () {
    // 1. Portrait image (600x1200) inside square container (400x400) -> horizontal pillarboxing
    const portraitSize = Size(600, 1200);
    final portraitDisp = BoundingBoxOverlayPainter.computeDisplayedImageRect(
        portraitSize, const Size(400, 400));
    expect(portraitDisp.left, closeTo(100.0, 0.01));
    expect(portraitDisp.top, closeTo(0.0, 0.01));
    expect(portraitDisp.width, closeTo(200.0, 0.01));
    expect(portraitDisp.height, closeTo(400.0, 0.01));

    final obj = VisualObject(
      label: 'Exam Date',
      type: 'text_highlight',
      x: 120,
      y: 300,
      width: 300,
      height: 120,
      normX: 0.2,
      normY: 0.25,
      normW: 0.5,
      normH: 0.1,
      data: 'Exam Date',
      locationDesc: 'In-Image Text',
      confidence: '0.95',
    );
    final portraitBox = BoundingBoxOverlayPainter.computePaintRect(
        obj, portraitDisp,
        imageSize: portraitSize)!;
    expect(portraitBox.left, closeTo(140.0, 0.01)); // 100 + 0.2 * 200
    expect(portraitBox.top, closeTo(100.0, 0.01)); // 0 + 0.25 * 400
    expect(portraitBox.width, closeTo(100.0, 0.01));
    expect(portraitBox.height, closeTo(40.0, 0.01));

    // 2. Landscape image (1200x400) inside square container (360x360) -> vertical letterboxing
    const landscapeSize = Size(1200, 400);
    final landscapeDisp = BoundingBoxOverlayPainter.computeDisplayedImageRect(
        landscapeSize, const Size(360, 360));
    expect(landscapeDisp.left, closeTo(0.0, 0.01));
    expect(landscapeDisp.top, closeTo(120.0, 0.01));
    expect(landscapeDisp.width, closeTo(360.0, 0.01));
    expect(landscapeDisp.height, closeTo(120.0, 0.01));

    final landscapeBox = BoundingBoxOverlayPainter.computePaintRect(
        obj, landscapeDisp,
        imageSize: landscapeSize)!;
    expect(landscapeBox.left, closeTo(72.0, 0.01)); // 0 + 0.2 * 360
    expect(landscapeBox.top, closeTo(150.0, 0.01)); // 120 + 0.25 * 120
    expect(landscapeBox.width, closeTo(180.0, 0.01));
    expect(landscapeBox.height, closeTo(12.0, 0.01));

    // 3. Square image (800x800) inside portrait phone container (360x480) -> vertical padding
    const squareSize = Size(800, 800);
    final squareDisp = BoundingBoxOverlayPainter.computeDisplayedImageRect(
        squareSize, const Size(360, 480));
    expect(squareDisp.top, closeTo(60.0, 0.01));
    expect(squareDisp.width, closeTo(360.0, 0.01));
    expect(squareDisp.height, closeTo(360.0, 0.01));

    // 4. Resize to tablet viewport (1024x768) with same portrait image -> adapts proportionally
    final tabletDisp = BoundingBoxOverlayPainter.computeDisplayedImageRect(
        portraitSize, const Size(1024, 768));
    expect(tabletDisp.left, closeTo(320.0, 0.01)); // (1024 - 384) / 2
    expect(tabletDisp.width, closeTo(384.0, 0.01));
    expect(tabletDisp.height, closeTo(768.0, 0.01));
  });

  testWidgets(
      'Phase 2D.4 — DocumentDetailScreen places CustomPaint inside InteractiveViewer, renders entities, and toggles highlights',
      (tester) async {
    final obj = VisualObject(
      label: 'Text Match: EXAMINATION DATE',
      type: 'text_highlight',
      x: 60,
      y: 320,
      width: 480,
      height: 40,
      normX: 0.0857,
      normY: 0.2667,
      normW: 0.6857,
      normH: 0.0333,
      data: 'EXAMINATION DATE 18 MAY 2026',
      locationDesc: 'In-Image Text',
      confidence: '0.94',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: DocumentDetailScreen(
          title: 'loc01_portrait_exam.png',
          imageUrl: 'http://127.0.0.1:8000/uploads/loc01_portrait_exam.png',
          extractedText:
              'STUDENT NAME ROHAN SHARMA\nEXAMINATION DATE 18 MAY 2026',
          visualObjects: [obj],
          entities: const {
            'dates': ['18 MAY 2026'],
            'amounts': ['RS 4500'],
            'total_entities': 2,
            'has_entities': true,
          },
          imageWidth: 700,
          imageHeight: 1200,
          testImageBuilder: (_, fit) =>
              Container(color: const Color(0xFFE2E8F0)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // CustomPaint sits inside InteractiveViewer and receives exact Size(700, 1200)
    final painterFinder = find.descendant(
      of: find.byType(InteractiveViewer),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is BoundingBoxOverlayPainter,
      ),
    );
    expect(painterFinder, findsOneWidget);
    final painter = tester.widget<CustomPaint>(painterFinder).painter!
        as BoundingBoxOverlayPainter;
    expect(painter.imageSize, const Size(700, 1200));

    // Extracted entities chips are rendered while internal flags like total_entities are hidden
    expect(find.text('DATES: 18 MAY 2026'), findsOneWidget);
    expect(find.text('AMOUNTS: RS 4500'), findsOneWidget);
    expect(find.textContaining('TOTAL ENTITIES'), findsNothing);

    // Toggle highlights off & back on
    await tester.tap(find.byTooltip('Toggle OCR Highlights'));
    await tester.pumpAndSettle();
    expect(painterFinder, findsNothing);

    await tester.tap(find.byTooltip('Toggle OCR Highlights'));
    await tester.pumpAndSettle();
    expect(painterFinder, findsOneWidget);
  });

  testWidgets(
      'Phase 2D.4 — SearchTab forwards query-specific boxes and imageWidth/imageHeight to DocumentDetailScreen',
      (tester) async {
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/search') {
        return http.Response(
          jsonEncode({
            'query': 'Examination Date',
            'search_type': 'keyword',
            'count': 1,
            'total_matches': 1,
            'message': 'Found 1 relevant document(s).',
            'results': [
              {
                'id': 1,
                'image_name': 'loc01_portrait_exam.png',
                'image_url': '/uploads/loc01_portrait_exam.png',
                'matched_text':
                    'STUDENT NAME ROHAN SHARMA\nEXAMINATION DATE 18 MAY 2026\nEXAMINATION HALL BLOCK C',
                'preview_snippet': 'EXAMINATION DATE 18 MAY 2026',
                'similarity_score': 1.0,
                'search_type': 'keyword',
                'image_width': 700,
                'image_height': 1200,
                'file_size_bytes': 24576,
                'primary_date': '2026-05-18',
                'visual_objects': [
                  {
                    'type': 'text_highlight',
                    'label': 'Text Match: EXAMINATION DATE 18 MAY 2026',
                    'bbox': {'x': 60, 'y': 320, 'width': 480, 'height': 40},
                    'normalized_bbox': {
                      'x': 0.0857,
                      'y': 0.2667,
                      'width': 0.6857,
                      'height': 0.0333
                    },
                    'data': 'Matched Text: EXAMINATION DATE 18 MAY 2026',
                  },
                ],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });

    await tester.pumpWidget(
        const MaterialApp(home: SearchTab(initialQuery: 'Examination Date')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('loc01_portrait_exam.png'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final detailFinder = find.byType(DocumentDetailScreen);
    expect(detailFinder, findsOneWidget);
    final detail = tester.widget<DocumentDetailScreen>(detailFinder);
    expect(detail.imageWidth, 700);
    expect(detail.imageHeight, 1200);
    expect(detail.visualObjects.length, 1);
    expect(detail.visualObjects.first.label, contains('EXAMINATION DATE'));
  });
}
