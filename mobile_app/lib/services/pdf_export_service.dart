import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class SavedPdfResult {
  final String filePath;
  final String displayLocation;
  final String fileName;
  final int sizeBytes;

  const SavedPdfResult({
    required this.filePath,
    required this.displayLocation,
    required this.fileName,
    required this.sizeBytes,
  });

  String get formattedSizeKb => (sizeBytes / 1024).toStringAsFixed(1);
}

class PdfExportException implements Exception {
  final String message;

  const PdfExportException(this.message);

  @override
  String toString() => message;
}

class PdfExportService {
  static const MethodChannel _channel =
      MethodChannel('com.example.ai_image_search/pdf_export');

  @visibleForTesting
  static Future<SavedPdfResult> Function(List<int> bytes, String fileName)?
      testSaveHandler;

  @visibleForTesting
  static Future<void> Function(String filePath)? testOpenHandler;

  @visibleForTesting
  static Future<void> Function(String filePath, String title)? testShareHandler;

  @visibleForTesting
  static void resetForTesting() {
    testSaveHandler = null;
    testOpenHandler = null;
    testShareHandler = null;
  }

  static void validatePdfBytes(List<int> bytes) {
    if (bytes.isEmpty) {
      throw const PdfExportException('Server returned an empty PDF file.');
    }
    if (bytes.length < 5 ||
        bytes[0] != 0x25 || // %
        bytes[1] != 0x50 || // P
        bytes[2] != 0x44 || // D
        bytes[3] != 0x46 || // F
        bytes[4] != 0x2D) { // -
      throw const PdfExportException('Downloaded file is not a valid PDF document.');
    }
  }

  static String sanitizeFileName(String rawName) {
    final base = rawName
        .replaceAll(RegExp(r'\.(jpg|jpeg|png|webp|pdf)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .trim();
    final stem = base.isEmpty ? 'doculens_document' : base;
    return '${stem}_searchable.pdf';
  }

  static Future<SavedPdfResult> savePdf(
    List<int> bytes, {
    required String suggestedName,
  }) async {
    validatePdfBytes(bytes);
    final fileName = sanitizeFileName(suggestedName);

    if (testSaveHandler != null) {
      return testSaveHandler!(bytes, fileName);
    }

    if (!kIsWeb && Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>('savePdf', {
          'bytes': Uint8List.fromList(bytes),
          'fileName': fileName,
        });
        if (raw == null || (raw['cachePath'] as String? ?? '').isEmpty) {
          throw const PdfExportException('Could not save PDF to device storage.');
        }
        return SavedPdfResult(
          filePath: raw['cachePath'] as String,
          displayLocation: (raw['displayLocation'] as String?) ?? 'Downloads/DocuLens/$fileName',
          fileName: (raw['fileName'] as String?) ?? fileName,
          sizeBytes: bytes.length,
        );
      } on PlatformException catch (e) {
        throw PdfExportException(e.message ?? 'Failed to save PDF on Android.');
      }
    }

    // Fallback for desktop/test environments (synchronous so FakeAsync widget tests never stall)
    final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}doculens_exports');
    dir.createSync(recursive: true);
    final outFile = File('${dir.path}${Platform.pathSeparator}$fileName');
    outFile.writeAsBytesSync(bytes, flush: true);
    return SavedPdfResult(
      filePath: outFile.path,
      displayLocation: outFile.path,
      fileName: fileName,
      sizeBytes: bytes.length,
    );
  }

  static Future<void> openPdf(String filePath) async {
    if (testOpenHandler != null) {
      await testOpenHandler!(filePath);
      return;
    }
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('openPdf', {'path': filePath});
      } on PlatformException catch (e) {
        throw PdfExportException(e.message ?? 'Unable to open exported PDF.');
      }
      return;
    }
    throw const PdfExportException('Opening PDFs natively is supported on Android devices.');
  }

  static Future<void> sharePdf(String filePath, {String title = 'Share Searchable PDF'}) async {
    if (testShareHandler != null) {
      await testShareHandler!(filePath, title);
      return;
    }
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('sharePdf', {'path': filePath, 'title': title});
      } on PlatformException catch (e) {
        throw PdfExportException(e.message ?? 'Unable to share exported PDF.');
      }
      return;
    }
    throw const PdfExportException('Sharing PDFs natively is supported on Android devices.');
  }
}
