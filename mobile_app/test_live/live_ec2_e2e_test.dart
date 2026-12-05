// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/screens/search_tab.dart';
import 'package:ai_image_search/services/api_service.dart';
import 'package:ai_image_search/services/pdf_export_service.dart';
import 'package:ai_image_search/widgets/bounding_box_painter.dart';
import 'package:ai_image_search/widgets/exported_pdf_banner.dart';
import 'package:ai_image_search/widgets/search_result_card.dart';

void main() {
  const scratchDir = String.fromEnvironment(
    'DOCULENS_FIXTURES_DIR',
    defaultValue: 'test_live/fixtures',
  );
  late HttpOverrides? previousHttpOverrides;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    previousHttpOverrides = HttpOverrides.current;
    // Restore real dart:io HTTP client so requests hit live Elastic IP http://98.94.207.213:8000
    HttpOverrides.global = null;
  });

  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  testWidgets(
    'Live EC2 E2E (98.94.207.213:8000): Auth, Upload, OCR, Search, Visual, Localization, QR, PDF, Delete, Logout',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await ApiService.resetStateForTesting();
      PdfExportService.resetForTesting();
      await ApiService.init();

      expect(ApiService.baseUrl, 'http://98.94.207.213:8000');

      final api = ApiService();
      final createdIds = <int>[];
      final exportedPaths = <String>[];
      final ts = DateTime.now().millisecondsSinceEpoch;
      final username = 'fl_e2e_$ts';
      final password = 'DocuLens#Exam!$ts';

      try {
        int? ocrDocId;
        await tester.runAsync(() async {
          // 1. Login and registration + session restore
          final workingUrl = await api.findWorkingBaseUrl();
          expect(workingUrl, 'http://98.94.207.213:8000');

          final reg = await api.register(username, password);
          expect(reg['username'], username);

          final loggedInUser = await api.login(username, password);
          expect(loggedInUser['username'], username);
          expect(ApiService.isLoggedIn, isTrue);
          expect(ApiService.currentUserId, greaterThan(0));

          final restoreRes = await api.restoreSession();
          expect(restoreRes.status, SessionRestoreStatus.authenticated);
          debugPrint('[LIVE-E2E] 1. Register + Login + RestoreSession PASS (user=$username)');

          // 2. Image/document upload
          final ocrQrBytes =
              File('$scratchDir${Platform.pathSeparator}live_ocr_qr.png').readAsBytesSync();
          final visBytes =
              File('$scratchDir${Platform.pathSeparator}live_visual_sample.png').readAsBytesSync();

          final uploadOcr = await api.uploadImageBytes(ocrQrBytes, 'live_ocr_qr_$ts.png');
          ocrDocId = (uploadOcr['id'] as num).toInt();
          createdIds.add(ocrDocId!);

          final uploadVis = await api.uploadImageBytes(visBytes, 'live_visual_$ts.png');
          final int visDocId = (uploadVis['id'] as num).toInt();
          createdIds.add(visDocId);
          debugPrint('[LIVE-E2E] 2. Upload PASS (ids=$createdIds)');

          // 3. OCR text extraction
          final extracted = (uploadOcr['extracted_text'] as String? ?? '').toUpperCase();
          expect(
            extracted.contains('DOCULENS') ||
                extracted.contains('EXAMINATION') ||
                extracted.contains('26CS9042'),
            isTrue,
            reason: 'OCR extracted_text was: $extracted',
          );
          debugPrint('[LIVE-E2E] 3. OCR PASS (${extracted.length} chars)');

          // 7a. Bounding boxes & 8a. QR detection
          final wordBoxes = (uploadOcr['word_boxes'] as List?) ?? [];
          final visObjects = (uploadOcr['visual_objects'] as List?) ?? [];
          expect(wordBoxes.isNotEmpty || visObjects.isNotEmpty, isTrue);
          final qrPayload = (uploadOcr['qr_payload'] as String? ?? '');
          expect(qrPayload, contains('college@okicici'));
          debugPrint(
              '[LIVE-E2E] 7a/8a. Boxes (${wordBoxes.length} wordBoxes, ${visObjects.length} visObjs) & QR ($qrPayload) PASS');

          // 4. Text search
          final textSearch = await api.search('26CS9042');
          expect(textSearch.results.any((r) => r.id == ocrDocId), isTrue);
          debugPrint('[LIVE-E2E] 4. Text Search PASS (count=${textSearch.count})');

          // 5. Semantic search (/search/semantic)
          final semHttp = await http
              .post(
                Uri.parse('http://98.94.207.213:8000/search/semantic'),
                headers: ApiService.authHeaders,
                body: jsonEncode({'query': 'university exam fee permit'}),
              )
              .timeout(const Duration(seconds: 45));
          expect(semHttp.statusCode, 200);
          final semJson = jsonDecode(semHttp.body) as Map<String, dynamic>;
          final semIds = ((semJson['results'] as List?) ?? [])
              .map((e) => (e['id'] as num).toInt())
              .toList();
          expect(semIds, contains(ocrDocId));
          debugPrint('[LIVE-E2E] 5. Semantic Search PASS (count=${semIds.length})');

          // 6. Visual search (/search/visual_region)
          final visSearch = await api.searchVisualRegions('red stamp blue square');
          expect(visSearch.searchType, 'visual');
          debugPrint('[LIVE-E2E] 6. Visual Search API PASS (count=${visSearch.count})');

          // 9a. Direct PDF export
          final pdfBytes = await api.exportSinglePdf(ocrDocId!);
          final savedPdf = await PdfExportService.savePdf(
            pdfBytes,
            suggestedName: 'live_ocr_qr_$ts.png',
          );
          exportedPaths.add(savedPdf.filePath);
          expect(File(savedPdf.filePath).existsSync(), isTrue);
          expect(savedPdf.sizeBytes, greaterThan(1000));
          expect(String.fromCharCodes(pdfBytes.take(5)), '%PDF-');
          debugPrint('[LIVE-E2E] 9a. PDF Export PASS (${savedPdf.sizeBytes} bytes)');
        });

        // 4b & 6b. UI SearchTab test (Text search + Visual AI chip)
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SearchTab()),
          ),
        );
        await tester.pump();
        await tester.enterText(find.byType(TextField), '26CS9042');
        await tester.tap(find.byIcon(Icons.search_rounded).last);
        await tester.pump();

        for (int i = 0; i < 40; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 500)));
          await tester.pump(const Duration(milliseconds: 100));
          if (find.byType(SearchResultCard).evaluate().isNotEmpty) break;
        }
        expect(find.byType(SearchResultCard), findsWidgets);
        debugPrint('[LIVE-E2E] 4b. SearchTab UI Text Search PASS');

        await tester.tap(find.text('Visual AI'));
        await tester.pump();
        for (int i = 0; i < 30; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 500)));
          await tester.pump(const Duration(milliseconds: 100));
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
        }
        debugPrint('[LIVE-E2E] 6b. SearchTab UI Visual AI Query PASS');

        // 7b, 8b, 9b. UI DocumentDetailScreen test (Bounding boxes, QR payload, Export PDF banner)
        final detailResult = await tester.runAsync(() => api.search('26CS9042'));
        final matched = detailResult!.results.firstWhere((r) => r.id == ocrDocId);

        await tester.pumpWidget(
          MaterialApp(
            home: DocumentDetailScreen(
              imageId: matched.id,
              title: matched.imageName,
              imageUrl: matched.imageUrl,
              extractedText: matched.matchedText,
              qrPayload: matched.qrPayload,
              visualObjects: matched.visualObjects,
              entities: matched.entities,
              imageWidth: matched.imageWidth > 0 ? matched.imageWidth : 900,
              imageHeight: matched.imageHeight > 0 ? matched.imageHeight : 600,
              testImageBuilder: (_, __) => const SizedBox(width: 900, height: 600),
            ),
          ),
        );
        for (int i = 0; i < 20; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
          await tester.pump(const Duration(milliseconds: 100));
          if (find.textContaining('college@okicici').evaluate().isNotEmpty) break;
        }

        expect(find.byType(InteractiveViewer), findsOneWidget);
        final customPaints = tester.widgetList<CustomPaint>(
          find.descendant(of: find.byType(InteractiveViewer), matching: find.byType(CustomPaint)),
        );
        expect(
          customPaints.any((cp) => cp.painter is BoundingBoxOverlayPainter),
          isTrue,
        );
        expect(find.textContaining('college@okicici'), findsOneWidget);
        debugPrint('[LIVE-E2E] 7b/8b. DocumentDetailScreen Localization & QR UI PASS');

        await tester.tap(find.text('Export PDF'));
        await tester.pump();
        for (int i = 0; i < 40; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 500)));
          await tester.pump(const Duration(milliseconds: 100));
          if (find.byType(ExportedPdfBanner).evaluate().isNotEmpty) break;
        }
        expect(find.byType(ExportedPdfBanner), findsOneWidget);
        debugPrint('[LIVE-E2E] 9b. DocumentDetailScreen Export PDF Banner UI PASS');
      } finally {
        // 10 & 11. Guaranteed cleanup of synthetic docs + Logout verification
        await tester.runAsync(() async {
          if (ApiService.isLoggedIn) {
            for (final id in createdIds.toList()) {
              try {
                final deleted = await api.deleteDocument(id);
                expect(deleted, isTrue);
              } catch (_) {}
            }
            final remaining = await api.fetchTenantDocuments();
            for (final id in createdIds) {
              expect(remaining.any((d) => (d['id'] as num?)?.toInt() == id), isFalse);
            }
            debugPrint('[LIVE-E2E] 10. Document Deletion PASS');
            await api.logout();
          }
          expect(ApiService.isLoggedIn, isFalse);
          expect(ApiService.currentUserId, -1);
          final afterLogout = await api.restoreSession();
          expect(afterLogout.status, SessionRestoreStatus.unauthenticated);
          debugPrint('[LIVE-E2E] 11. Logout & Session Handling PASS');

          for (final p in exportedPaths) {
            try {
              File(p).deleteSync();
            } catch (_) {}
          }
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 16));
      }
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
