import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/screens/vault_tab.dart';
import 'package:ai_image_search/services/api_service.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'doculens_custom_ip': 'http://127.0.0.1:8000',
    });
    FlutterSecureStorage.setMockInitialValues({
      'doculens_auth_jwt': 'valid.option1.jwt',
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
      'Option 1 — DocumentDetailScreen loads Related Docs, renders QR payload, exports PDF, and deletes document',
      (tester) async {
    bool deletedCalled = false;
    bool deleteHttpCalled = false;
    bool pdfHttpCalled = false;

    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/images/42/relationships') {
        return http.Response(
          jsonEncode({
            'image_id': 42,
            'canonical_image_id': null,
            'relationships': [
              {
                'image_id': 43,
                'image_name': 'hostel_slip_43.png',
                'image_url': '/uploads/hostel_slip_43.png',
                'relationship_type': 'shared_application_id',
                'confidence_score': 1.0,
                'evidence': 'APP-2026-8841',
                'reason': "Shares Application Id: 'APP-2026-8841'",
              }
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/images/42/export-pdf') {
        pdfHttpCalled = true;
        return http.Response.bytes(
            Uint8List.fromList('%PDF-1.4\n1 0 obj\n%%EOF'.codeUnits), 200);
      }
      if (req.method == 'DELETE' && req.url.path == '/images/42') {
        deleteHttpCalled = true;
        return http.Response(jsonEncode({'status': 'success'}), 200);
      }
      return http.Response('Not Found', 404);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => DocumentDetailScreen(
                        imageId: 42,
                        title: 'fee_receipt_42.png',
                        imageUrl: '',
                        extractedText: 'UNIVERSITY FEE RECEIPT APP-2026-8841',
                        qrPayload: 'upi://pay?pa=college@okicici&pn=College',
                        testImageBuilder: (_, __) =>
                            const SizedBox(width: 200, height: 150),
                        onDeleted: () => deletedCalled = true,
                      ),
                    ),
                  );
                },
                child: const Text('Open Detail'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Detail'));
    await tester.pumpAndSettle();

    // 1. QR code payload & Related Documents fetched from real response
    expect(
        find.text('upi://pay?pa=college@okicici&pn=College'), findsOneWidget);
    expect(find.text('hostel_slip_43.png'), findsOneWidget);
    expect(find.textContaining('Related by Application ID'), findsOneWidget);

    // 2. Single PDF Export
    await tester.tap(find.text('Export PDF'));
    await tester.pumpAndSettle();
    expect(pdfHttpCalled, isTrue);
    expect(find.textContaining('Searchable PDF ready'), findsOneWidget);

    // 3. Confirmed Delete
    await tester.tap(find.byTooltip('Delete document'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Document?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(deleteHttpCalled, isTrue);
    expect(deletedCalled, isTrue);
    expect(find.text('Open Detail'), findsOneWidget);
  });

  testWidgets(
      'Option 1 — VaultTab Multi-PDF selection sends selected IDs to POST /images/export-multi-pdf',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    List<dynamic>? exportedIds;

    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/images') {
        return http.Response(
          jsonEncode([
            {
              'id': 101,
              'image_name': 'doc_one.png',
              'image_url': '/uploads/doc_one.png',
              'extracted_text': 'RECEIPT ONE',
              'file_size_bytes': 12000,
              'primary_date': '2026-11-24',
              'qr_payload': 'upi://pay?pa=one@sbi',
            },
            {
              'id': 102,
              'image_name': 'doc_two.png',
              'image_url': '/uploads/doc_two.png',
              'extracted_text': 'RECEIPT TWO',
              'file_size_bytes': 14000,
              'primary_date': '2026-11-25',
              'qr_payload': '',
            },
          ]),
          200,
        );
      }
      if (req.method == 'POST' && req.url.path == '/images/export-multi-pdf') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        exportedIds = body['image_ids'] as List<dynamic>?;
        return http.Response.bytes(
            Uint8List.fromList('%PDF-1.4\nMULTIPAGE\n%%EOF'.codeUnits), 200);
      }
      return http.Response('Not Found', 404);
    });

    await tester.pumpWidget(const MaterialApp(home: VaultTab()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Multi PDF'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('doc_one.png'));
    await tester.tap(find.text('doc_one.png'));
    await tester.ensureVisible(find.text('doc_two.png'));
    await tester.tap(find.text('doc_two.png'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Export 2 PDF'));
    await tester.pumpAndSettle();

    expect(exportedIds, unorderedEquals([101, 102]));
    expect(
        find.textContaining('Multi-page PDF ready (2 docs,'), findsOneWidget);
  });
}
