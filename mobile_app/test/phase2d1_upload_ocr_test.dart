import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/auth_screen.dart';
import 'package:ai_image_search/screens/camera_scan_screen.dart';
import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/screens/gallery_import_screen.dart';
import 'package:ai_image_search/services/api_service.dart';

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
      'Phase 2D.1 — CameraScanScreen parses top-level /upload JSON into DocumentDetailScreen',
      (tester) async {
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/upload') {
        return http.Response(
          jsonEncode({
            'id': 42,
            'image_name': 'ticket_abc123.jpg',
            'image_url': '/uploads/ticket_abc123.jpg',
            'extracted_text': 'Examination Hall Ticket 2026',
            'file_size_bytes': 40960,
            'image_width': 750,
            'image_height': 480,
            'file_format': 'jpeg',
            'primary_date': '2026-10-14',
            'entities': {
              'ids': [
                {'type': 'ID', 'value': '012'}
              ]
            },
            'visual_objects': [
              {
                'label': 'OCR Text: Examination',
                'type': 'text_highlight',
                'bbox': {'x': 17, 'y': 13, 'width': 120, 'height': 40},
                'normalized_bbox': {
                  'x': 0.0227,
                  'y': 0.0271,
                  'width': 0.16,
                  'height': 0.0833
                },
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
      MaterialApp(
        home: CameraScanScreen(
          testPickImage: (_) async => XFile.fromData(
            Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
            name: 'local_cam.jpg',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify fake Flash icon was removed and honest format badge is shown
    expect(find.byIcon(Icons.flash_off_rounded), findsNothing);
    expect(find.text('JPG / PNG / WEBP'), findsOneWidget);

    // Tap gallery trigger on CameraScanScreen
    await tester.tap(find.byIcon(Icons.photo_library_outlined));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final detailFinder = find.byType(DocumentDetailScreen);
    expect(detailFinder, findsOneWidget);
    final detail = tester.widget<DocumentDetailScreen>(detailFinder);
    expect(detail.title, 'ticket_abc123.jpg');
    expect(detail.imageUrl, 'http://127.0.0.1:8000/uploads/ticket_abc123.jpg');
    expect(detail.extractedText, 'Examination Hall Ticket 2026');
    expect(detail.fileSize, '40 KB');
    expect(detail.visualObjects.length, 1);
  });

  testWidgets(
      'Phase 2D.1 — CameraScanScreen redirects to AuthScreen on HTTP 401 upload',
      (tester) async {
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/upload') {
        return http.Response(jsonEncode({'detail': 'Invalid token'}), 401);
      }
      return http.Response('error', 500);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: CameraScanScreen(
          testPickImage: (_) async => XFile.fromData(
            Uint8List.fromList(<int>[9, 8, 7]),
            name: 'doc.png',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.photo_library_outlined));
    await tester.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
  });

  // Valid 1x1 transparent PNG bytes so Image.memory codec resolves cleanly in testWidgets
  final Uint8List valid1x1Png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  );

  testWidgets(
      'Phase 2D.1 — GalleryImportScreen reports upload failure cleanly instead of fake success',
      (tester) async {
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/upload') {
        return http.Response(
          jsonEncode({'detail': 'Invalid or corrupted image file'}),
          400,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('err', 500);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: GalleryImportScreen(
          testPickFiles: () async => [
            PlatformFile(
              name: 'corrupt_scan.jpg',
              size: valid1x1Png.length,
              bytes: valid1x1Png,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Fake Recent / Albums tabs removed; honest Select All / Clear controls exist
    expect(find.text('Recent'), findsNothing);
    expect(find.text('Albums'), findsNothing);
    expect(find.text('Select All'), findsOneWidget);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Import'));
    await tester.pumpAndSettle();

    // Must remain on GalleryImportScreen and display failure banner, NOT fake green Imported message
    expect(find.byType(GalleryImportScreen), findsOneWidget);
    expect(find.textContaining('Import failed:'), findsOneWidget);
    expect(find.textContaining('Imported 0 documents'), findsNothing);
  });

  testWidgets(
      'Phase 2D.1 — GalleryImportScreen reports queued count on real upload success',
      (tester) async {
    int uploaded = 0;
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/upload') {
        uploaded++;
        return http.Response(
          jsonEncode({
            'id': uploaded,
            'image_name': 'gallery_ok.png',
            'image_url': '/uploads/gallery_ok.png',
            'status': 'queued',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });

    bool? popResult;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  popResult = await Navigator.of(ctx).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => GalleryImportScreen(
                        testPickFiles: () async => [
                          PlatformFile(
                            name: 'gallery_ok.png',
                            size: valid1x1Png.length,
                            bytes: valid1x1Png,
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: const Text('Open Import'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Import'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ElevatedButton, 'Import'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(uploaded, 1);
    expect(find.textContaining('Queued 1 document(s)'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(popResult, isTrue);
  });
}
