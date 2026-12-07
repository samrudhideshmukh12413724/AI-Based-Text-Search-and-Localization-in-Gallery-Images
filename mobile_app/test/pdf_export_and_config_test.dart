import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/services/api_service.dart';
import 'package:ai_image_search/services/pdf_export_service.dart';
import 'package:ai_image_search/widgets/exported_pdf_banner.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'doculens_auth_jwt': 'valid.pdf.jwt',
    });
    await ApiService.resetStateForTesting();
    ApiService.allowCustomUrlForTesting = true;
    PdfExportService.resetForTesting();
    await ApiService.init();
  });

  tearDown(() async {
    ApiService.testHttpClient = null;
    PdfExportService.resetForTesting();
    await ApiService.resetStateForTesting();
  });

  test('Production Elastic IP default and local web separation', () async {
    expect(ApiService.defaultLiveTunnelUrl, 'http://98.94.207.213:8000');
    expect(ApiService.baseUrl, 'http://98.94.207.213:8000');

    // Local development custom IP remains cleanly configurable without touching production constant
    ApiService.setCustomIp('http://127.0.0.1:8000', persist: false);
    expect(ApiService.baseUrl, 'http://127.0.0.1:8000');
    ApiService.setCustomIp('', persist: false);
    expect(ApiService.baseUrl, 'http://98.94.207.213:8000');
  });

  test('PdfExportService validates %PDF- header and rejects invalid payloads',
      () async {
    expect(
      () => PdfExportService.validatePdfBytes([]),
      throwsA(isA<PdfExportException>()),
    );
    expect(
      () => PdfExportService.validatePdfBytes('not a pdf'.codeUnits),
      throwsA(isA<PdfExportException>()),
    );

    final validBytes = '%PDF-1.4\n%test\n%%EOF'.codeUnits;
    final saved = await PdfExportService.savePdf(validBytes,
        suggestedName: 'Exam Sheet.jpg');
    expect(saved.fileName, 'Exam_Sheet_searchable.pdf');
    expect(File(saved.filePath).existsSync(), isTrue);
    expect(File(saved.filePath).readAsBytesSync().take(5).toList(),
        [0x25, 0x50, 0x44, 0x46, 0x2D]);
    await File(saved.filePath).delete();
  });

  testWidgets(
      'DocumentDetailScreen saves PDF and provides Open and Share actions plus error reporting',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    bool openCalled = false;
    bool shareCalled = false;

    PdfExportService.testSaveHandler = (bytes, name) async => SavedPdfResult(
          filePath: '/tmp/$name',
          displayLocation: 'Downloads/DocuLens/$name',
          fileName: name,
          sizeBytes: bytes.length,
        );
    PdfExportService.testOpenHandler = (_) async {
      openCalled = true;
    };
    PdfExportService.testShareHandler = (_, __) async {
      shareCalled = true;
    };

    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/images/77/relationships') {
        return http.Response(
            jsonEncode({'image_id': 77, 'relationships': []}), 200);
      }
      if (req.url.path == '/images/77/export-pdf') {
        return http.Response.bytes(
            Uint8List.fromList('%PDF-1.4\n%%EOF'.codeUnits), 200);
      }
      return http.Response('Not found', 404);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: DocumentDetailScreen(
          imageId: 77,
          title: 'marksheet.png',
          imageUrl: '',
          extractedText: 'UNIVERSITY MARKSHEET',
          testImageBuilder: (_, __) => const SizedBox(width: 200, height: 150),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Export PDF'));
    await tester.pumpAndSettle();

    expect(find.byType(ExportedPdfBanner), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ExportedPdfBanner),
        matching:
            find.textContaining('Downloads/DocuLens/marksheet_searchable.pdf'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Open PDF'));
    await tester.pumpAndSettle();
    expect(openCalled, isTrue);

    await tester.tap(find.text('Share PDF'));
    await tester.pumpAndSettle();
    expect(shareCalled, isTrue);
  });

  testWidgets('DocumentDetailScreen shows useful error when PDF export fails',
      (tester) async {
    ApiService.testHttpClient = MockClient((req) async {
      if (req.url.path == '/images/78/relationships') {
        return http.Response(
            jsonEncode({'image_id': 78, 'relationships': []}), 200);
      }
      if (req.url.path == '/images/78/export-pdf') {
        return http.Response(
            jsonEncode({'detail': 'Image file not found on disk'}), 404);
      }
      return http.Response('Not found', 404);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: DocumentDetailScreen(
          imageId: 78,
          title: 'missing.png',
          imageUrl: '',
          extractedText: 'TEST',
          testImageBuilder: (_, __) => const SizedBox(width: 200, height: 150),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Export PDF'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Image file not found on disk'), findsOneWidget);
    expect(find.byType(ExportedPdfBanner), findsNothing);
  });
}
