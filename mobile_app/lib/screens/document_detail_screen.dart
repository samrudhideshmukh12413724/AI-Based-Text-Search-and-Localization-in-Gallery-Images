import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/search_result.dart';
import '../services/api_service.dart';
import '../services/pdf_export_service.dart';
import '../services/upi_payment_info.dart';
import '../theme/app_theme.dart';
import '../widgets/bounding_box_painter.dart';
import '../widgets/exported_pdf_banner.dart';
import 'auth_screen.dart';
import 'steganography_lab_screen.dart';
import 'ai_tools_screen.dart';

class DocumentDetailScreen extends StatefulWidget {
  final int? imageId;
  final String title;
  final String imageUrl;
  final String extractedText;
  final String? qrPayload;
  final String? indexingStatus;
  final List<VisualObject> visualObjects;
  final Map<String, dynamic>? entities;
  final String? fileType;
  final String? fileSize;
  final String? date;
  final int? imageWidth;
  final int? imageHeight;
  final VoidCallback? onDeleted;
  final Widget Function(BuildContext, BoxFit)? testImageBuilder;

  const DocumentDetailScreen({
    super.key,
    this.imageId,
    required this.title,
    required this.imageUrl,
    required this.extractedText,
    this.qrPayload,
    this.indexingStatus,
    this.visualObjects = const [],
    this.entities,
    this.fileType,
    this.fileSize,
    this.date,
    this.imageWidth,
    this.imageHeight,
    this.onDeleted,
    this.testImageBuilder,
  });

  @override
  State<DocumentDetailScreen> createState() => _DocumentDetailScreenState();
}

class _DocumentDetailScreenState extends State<DocumentDetailScreen> {
  final ApiService _api = ApiService();
  bool _showBoxes = true;
  bool _deleting = false;
  bool _exportingPdf = false;
  SavedPdfResult? _exportedPdf;
  bool _loadingRelationships = false;
  String? _relationshipsError;
  List<RelatedImage> _relatedDocs = [];
  Size? _resolvedImageSize;
  ImageStream? _imageStream;
  ImageStreamListener? _imageStreamListener;
  Map<String, dynamic>? _latestDocument;
  Timer? _indexingPollTimer;
  String _indexingStatus = 'completed';
  String? _indexingError;
  bool _indexingRefreshInProgress = false;
  int _indexingPollAttempts = 0;

  String? _activeAnalysisLoading; // 'summary' | 'invoice' | 'stego'
  String? _analysisError;
  Map<String, dynamic>? _summaryResult;
  Map<String, dynamic>? _invoiceResult;
  Map<String, dynamic>? _stegoVerifyResult;

  String get _currentExtractedText =>
      _latestDocument?['extracted_text']?.toString() ?? widget.extractedText;

  String get _currentQrPayload =>
      _latestDocument?['qr_payload']?.toString() ?? widget.qrPayload ?? '';

  String get _currentStegoPayload =>
      _latestDocument?['stego_payload']?.toString() ?? '';

  Map<String, dynamic>? get _currentEntities {
    final entities = _latestDocument?['entities'];
    if (entities is Map<String, dynamic>) return entities;
    return widget.entities;
  }

  List<VisualObject> get _currentVisualObjects {
    final objects = _latestDocument?['visual_objects'];
    if (objects is List) {
      return objects
          .whereType<Map<String, dynamic>>()
          .map(VisualObject.fromJson)
          .toList();
    }
    return widget.visualObjects;
  }

  bool get _hasPendingIndex =>
      _indexingStatus != 'completed' ||
      _currentExtractedText.toLowerCase().contains('indexing in background');

  @override
  void initState() {
    super.initState();
    _indexingStatus = widget.indexingStatus ??
        (widget.extractedText.toLowerCase().contains('indexing in background')
            ? 'queued'
            : 'completed');
    _initImageSize();
    if (widget.imageId != null) {
      _loadRelationships();
      if (_hasPendingIndex) _startIndexingPolling();
    }
  }

  void _startIndexingPolling() {
    _indexingPollTimer?.cancel();
    _indexingPollAttempts = 0;
    _indexingError = null;
    unawaited(_refreshIndexingState());
    _indexingPollTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) {
        _indexingPollAttempts++;
        if (_indexingPollAttempts > 40) {
          _indexingPollTimer?.cancel();
          if (mounted) {
            setState(() {
              _indexingError =
                  'Indexing is taking longer than expected. Check again later.';
            });
          }
          return;
        }
        unawaited(_refreshIndexingState());
      },
    );
  }

  Future<void> _refreshIndexingState() async {
    final docId = widget.imageId;
    if (docId == null || _indexingRefreshInProgress || !mounted) return;
    _indexingRefreshInProgress = true;
    try {
      final document = await _api.fetchImageMetadata(docId);
      if (!mounted) return;
      final status = document['indexing_status']?.toString() ?? 'completed';
      setState(() {
        _latestDocument = document;
        _indexingStatus = status;
        _indexingError = null;
      });
      if (status == 'completed' || status == 'failed') {
        _indexingPollTimer?.cancel();
      }
    } on AuthExpiredException catch (error) {
      _indexingPollTimer?.cancel();
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (_) => AuthScreen(initialNotice: error.message),
          ),
          (route) => false,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _indexingError = ApiService.cleanErrorMessage(error);
        });
      }
    } finally {
      _indexingRefreshInProgress = false;
    }
  }

  Future<void> _loadRelationships() async {
    final docId = widget.imageId;
    if (docId == null) return;
    setState(() {
      _loadingRelationships = true;
      _relationshipsError = null;
    });
    try {
      final resp = await _api.getRelationships(docId);
      if (mounted) {
        setState(() {
          _relatedDocs = resp.relationships;
          _loadingRelationships = false;
        });
      }
    } on AuthExpiredException catch (e) {
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
              builder: (_) => AuthScreen(initialNotice: e.message)),
          (route) => false,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _relationshipsError = ApiService.cleanErrorMessage(e);
          _loadingRelationships = false;
        });
      }
    }
  }

  Future<void> _confirmAndDelete() async {
    final docId = widget.imageId;
    if (docId == null || _deleting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Document?'),
        content: Text(
            'Permanently remove "${widget.title}" from your vault and search indexes?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.error),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deleting = true);
    try {
      await _api.deleteDocument(docId);
      if (!mounted) return;
      widget.onDeleted?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Document deleted from vault.')),
      );
      Navigator.of(context).pop(true);
    } on AuthExpiredException catch (e) {
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
              builder: (_) => AuthScreen(initialNotice: e.message)),
          (route) => false,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _deleting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ApiService.cleanErrorMessage(e)),
            backgroundColor: AppTheme.error,
          ),
        );
      }
    }
  }

  Future<void> _exportPdf() async {
    final docId = widget.imageId;
    if (docId == null || _exportingPdf) return;
    setState(() => _exportingPdf = true);
    try {
      final bytes = await _api.exportSinglePdf(docId);
      final saved = await PdfExportService.savePdf(
        bytes,
        suggestedName: widget.title,
      );
      if (!mounted) return;
      setState(() => _exportedPdf = saved);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              'Searchable PDF ready (${saved.formattedSizeKb} KB) · Saved to ${saved.displayLocation}'),
        ),
      );
    } on AuthExpiredException catch (e) {
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
              builder: (_) => AuthScreen(initialNotice: e.message)),
          (route) => false,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ApiService.cleanErrorMessage(e)),
            backgroundColor: AppTheme.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPdf = false);
    }
  }

  Future<void> _openExportedPdf() async {
    final pdf = _exportedPdf;
    if (pdf == null) return;
    try {
      await PdfExportService.openPdf(pdf.filePath);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(ApiService.cleanErrorMessage(e)),
              backgroundColor: AppTheme.error),
        );
      }
    }
  }

  Future<void> _shareExportedPdf() async {
    final pdf = _exportedPdf;
    if (pdf == null) return;
    try {
      await PdfExportService.sharePdf(pdf.filePath,
          title: 'Share ${pdf.fileName}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(ApiService.cleanErrorMessage(e)),
              backgroundColor: AppTheme.error),
        );
      }
    }
  }

  @override
  void didUpdateWidget(covariant DocumentDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.imageWidth != widget.imageWidth ||
        oldWidget.imageHeight != widget.imageHeight) {
      _disposeImageStream();
      _initImageSize();
    }
  }

  void _initImageSize() {
    if (widget.imageWidth != null &&
        widget.imageWidth! > 0 &&
        widget.imageHeight != null &&
        widget.imageHeight! > 0) {
      _resolvedImageSize = Size(
        widget.imageWidth!.toDouble(),
        widget.imageHeight!.toDouble(),
      );
      return;
    }
    _resolvedImageSize = null;
    if (widget.testImageBuilder != null || widget.imageUrl.trim().isEmpty) {
      return;
    }
    try {
      final provider =
          NetworkImage(widget.imageUrl, headers: ApiService.authHeaders);
      final stream = provider.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
        (ImageInfo info, bool _) {
          if (mounted && info.image.width > 0 && info.image.height > 0) {
            setState(() {
              _resolvedImageSize = Size(
                info.image.width.toDouble(),
                info.image.height.toDouble(),
              );
            });
          }
        },
        onError: (_, __) {},
      );
      stream.addListener(listener);
      _imageStream = stream;
      _imageStreamListener = listener;
    } catch (_) {}
  }

  void _disposeImageStream() {
    if (_imageStream != null && _imageStreamListener != null) {
      _imageStream!.removeListener(_imageStreamListener!);
    }
    _imageStream = null;
    _imageStreamListener = null;
  }

  @override
  void dispose() {
    _indexingPollTimer?.cancel();
    _disposeImageStream();
    super.dispose();
  }

  Widget _buildDocumentImage(BoxFit fit, {required bool darkPlaceholder}) {
    if (widget.testImageBuilder != null) {
      return widget.testImageBuilder!(context, fit);
    }
    return Image.network(
      widget.imageUrl,
      headers: ApiService.authHeaders,
      fit: fit,
      loadingBuilder: (_, child, progress) {
        if (progress == null) return child;
        return const Center(
            child: CircularProgressIndicator(color: AppTheme.primary));
      },
      errorBuilder: (_, __, ___) => Center(
        child: Icon(
          darkPlaceholder
              ? Icons.broken_image
              : Icons.insert_drive_file_outlined,
          size: 64,
          color: darkPlaceholder ? Colors.white54 : AppTheme.primary,
        ),
      ),
    );
  }

  List<MapEntry<String, String>> _extractDisplayEntities() {
    final out = <MapEntry<String, String>>[];
    final ents = _currentEntities;
    if (ents == null || ents.isEmpty) return out;
    const skipKeys = {'total_entities', 'has_entities', 'qr_metadata'};
    ents.forEach((k, v) {
      if (skipKeys.contains(k) || v == null) return;
      if (v is List) {
        final vals = v
            .map((e) => e?.toString().trim() ?? '')
            .where((s) => s.isNotEmpty)
            .toList();
        if (vals.isNotEmpty) {
          out.add(MapEntry(
              k.replaceAll('_', ' ').toUpperCase(), vals.take(3).join(', ')));
        }
      } else if (v is! bool) {
        final s = v.toString().trim();
        if (s.isNotEmpty && s != 'null' && s != '{}' && s != '[]') {
          out.add(MapEntry(k.replaceAll('_', ' ').toUpperCase(), s));
        }
      }
    });
    return out;
  }

  void _copyText() {
    Clipboard.setData(ClipboardData(text: _currentExtractedText));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('📋 Document text copied to clipboard!'),
        backgroundColor: AppTheme.success,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _openFullscreenViewer() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(widget.title, style: const TextStyle(fontSize: 16)),
            actions: [
              IconButton(
                icon: const Icon(Icons.copy),
                tooltip: 'Copy all text',
                onPressed: _copyText,
              ),
            ],
          ),
          body: LayoutBuilder(
            builder: (context, constraints) {
              return InteractiveViewer(
                panEnabled: true,
                boundaryMargin: const EdgeInsets.all(40),
                minScale: 0.5,
                maxScale: 6.0,
                child: SizedBox(
                  width: constraints.maxWidth,
                  height: constraints.maxHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Center(
                          child: _buildDocumentImage(BoxFit.contain,
                              darkPlaceholder: true)),
                      if (_showBoxes && _currentVisualObjects.isNotEmpty)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: BoundingBoxOverlayPainter(
                                visualObjects: _currentVisualObjects,
                                imageSize: _resolvedImageSize,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildIndexingStatus() {
    final failed = _indexingStatus == 'failed';
    final placeholder =
        _currentExtractedText.toLowerCase().contains('indexing in background');
    final completedWithoutText = _indexingStatus == 'completed' && placeholder;
    final message = failed
        ? 'Indexing failed. OCR text and QR contents may be unavailable.'
        : completedWithoutText
            ? 'The server marked indexing complete but returned no OCR text.'
            : 'OCR and QR contents are still being indexed ($_indexingStatus).';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: failed
            ? AppTheme.error.withValues(alpha: 0.08)
            : const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: failed
              ? AppTheme.error.withValues(alpha: 0.25)
              : const Color(0xFFFDE68A),
        ),
      ),
      child: Row(
        children: [
          if (!failed && !completedWithoutText)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(
              failed ? Icons.error_outline : Icons.info_outline,
              size: 18,
              color: failed ? AppTheme.error : const Color(0xFF92400E),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message, style: const TextStyle(fontSize: 11.5)),
                if (_indexingError != null)
                  Text(
                    _indexingError!,
                    style: const TextStyle(fontSize: 10.5),
                  ),
              ],
            ),
          ),
          TextButton(
            onPressed:
                _indexingRefreshInProgress ? null : _startIndexingPolling,
            child: const Text('Refresh'),
          ),
        ],
      ),
    );
  }

  Future<void> _runDocumentAction(
    String kind,
    Future<Map<String, dynamic>> Function() request,
    void Function(Map<String, dynamic> data) onSuccess,
  ) async {
    if (widget.imageId == null) return;
    setState(() {
      _activeAnalysisLoading = kind;
      _analysisError = null;
    });
    try {
      final data = await request();
      if (!mounted) return;
      setState(() {
        onSuccess(data);
      });
    } on AuthExpiredException {
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AuthScreen()),
        (route) => false,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _analysisError = ApiService.cleanErrorMessage(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _activeAnalysisLoading = null;
        });
      }
    }
  }

  Widget _buildDocumentToolsSection() {
    final isBusy = _activeAnalysisLoading != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        const Text(
          'Document Intelligence & Verification',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: AppTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ActionChip(
              avatar: _activeAnalysisLoading == 'summary'
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.summarize_outlined,
                      size: 16, color: AppTheme.primary),
              label: const Text('Summary'),
              onPressed: isBusy
                  ? null
                  : () => _runDocumentAction(
                        'summary',
                        () => _api.getDocumentSummary(widget.imageId!),
                        (data) => _summaryResult = data,
                      ),
            ),
            ActionChip(
              avatar: _activeAnalysisLoading == 'invoice'
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.receipt_long_outlined,
                      size: 16, color: AppTheme.primary),
              label: const Text('Analyze Receipt'),
              onPressed: isBusy
                  ? null
                  : () => _runDocumentAction(
                        'invoice',
                        () => _api.parseInvoice(widget.imageId!),
                        (data) => _invoiceResult = data,
                      ),
            ),
            ActionChip(
              avatar: _activeAnalysisLoading == 'stego'
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.verified_user_outlined,
                      size: 16, color: AppTheme.primary),
              label: const Text('Verify Stego'),
              onPressed: isBusy
                  ? null
                  : () => _runDocumentAction(
                        'stego',
                        () => _api.verifyStegoSignature(widget.imageId!),
                        (data) => _stegoVerifyResult = data,
                      ),
            ),
            ActionChip(
              avatar: const Icon(Icons.school_outlined,
                  size: 16, color: AppTheme.primary),
              label: const Text('Stego Lab'),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const SteganographyLabScreen(),
                  ),
                );
              },
            ),
            ActionChip(
              avatar: const Icon(Icons.auto_awesome_outlined,
                  size: 16, color: AppTheme.primary),
              label: const Text('AI Tools'),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => AiToolsScreen(
                      initialDocumentId: widget.imageId,
                      initialDocumentText: _currentExtractedText,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
        if (_analysisError != null) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Text(
              _analysisError!,
              style: const TextStyle(fontSize: 12, color: AppTheme.error),
            ),
          ),
        ],
        if (_summaryResult != null) ...[
          const SizedBox(height: 10),
          _buildInfoResultCard(
            title: 'Document Summary',
            icon: Icons.summarize_rounded,
            lines: [
              if (_summaryResult!['executive_summary'] != null)
                _summaryResult!['executive_summary'].toString(),
              if (_summaryResult!['summary'] != null)
                _summaryResult!['summary'].toString(),
              if (_summaryResult!['tone'] != null)
                'Tone: ${_summaryResult!['tone']}',
            ],
          ),
        ],
        if (_invoiceResult != null) ...[
          const SizedBox(height: 10),
          _buildInfoResultCard(
            title: 'Receipt / Invoice Analysis',
            icon: Icons.receipt_long_rounded,
            lines: [
              if (_invoiceResult!['vendor'] != null)
                'Vendor: ${_invoiceResult!['vendor']}',
              if (_invoiceResult!['grand_total'] != null)
                'Grand Total: ${_invoiceResult!['grand_total']}',
              if (_invoiceResult!['payment_mode'] != null)
                'Payment Mode: ${_invoiceResult!['payment_mode']}',
              if (_invoiceResult!['items'] is List)
                'Line Items Detected: ${(_invoiceResult!['items'] as List).length}',
            ],
          ),
        ],
        if (_stegoVerifyResult != null) ...[
          const SizedBox(height: 10),
          _buildInfoResultCard(
            title: 'Steganography Verification',
            icon: Icons.verified_user_rounded,
            lines: [
              'Verified: ${_stegoVerifyResult!['verified'] ?? _stegoVerifyResult!['is_valid'] ?? false}',
              if ((_stegoVerifyResult!['hidden_stego_text'] ?? '').toString().isNotEmpty)
                'Hidden Text: ${_stegoVerifyResult!['hidden_stego_text']}',
              if (_stegoVerifyResult!['status'] != null)
                'Status: ${_stegoVerifyResult!['status']}',
              if (_stegoVerifyResult!['message'] != null)
                _stegoVerifyResult!['message'].toString(),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildInfoResultCard({
    required String title,
    required IconData icon,
    required List<String> lines,
  }) {
    final visibleLines = lines.where((l) => l.trim().isNotEmpty).toList();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: AppTheme.primary),
              const SizedBox(width: 6),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            visibleLines.isEmpty
                ? 'No structured fields detected for this document.'
                : visibleLines.join('\n'),
            style: const TextStyle(
              fontSize: 12.5,
              color: AppTheme.textSecondary,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cleanExtracted = _currentExtractedText.trim();
    final entitiesList = _extractDisplayEntities();
    final upiPayments = UpiPaymentInfo.extract(
      entities: _currentEntities,
      qrPayload: _currentQrPayload,
      matchedText: _currentExtractedText,
    );

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          widget.title.toUpperCase(),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            icon: Icon(
              _showBoxes
                  ? Icons.highlight_rounded
                  : Icons.highlight_off_rounded,
              color: _showBoxes ? AppTheme.primary : AppTheme.textMuted,
            ),
            tooltip: 'Toggle OCR Highlights',
            onPressed: () => setState(() => _showBoxes = !_showBoxes),
          ),
          IconButton(
            icon: const Icon(Icons.copy_rounded),
            tooltip: 'Copy text',
            onPressed: _copyText,
          ),
          if (widget.imageId != null)
            IconButton(
              icon: _deleting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline_rounded,
                      color: AppTheme.error),
              tooltip: 'Delete document',
              onPressed: _deleting ? null : _confirmAndDelete,
            ),
        ],
      ),
      body: Column(
        children: [
          // Document Preview Area
          Expanded(
            flex: 5,
            child: Container(
              margin: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: GestureDetector(
                  onTap: _openFullscreenViewer,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) {
                          return InteractiveViewer(
                            minScale: 0.8,
                            maxScale: 4.0,
                            child: SizedBox(
                              width: constraints.maxWidth,
                              height: constraints.maxHeight,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Center(
                                      child: _buildDocumentImage(BoxFit.contain,
                                          darkPlaceholder: false)),
                                  if (_showBoxes &&
                                      _currentVisualObjects.isNotEmpty)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter: BoundingBoxOverlayPainter(
                                            visualObjects:
                                                _currentVisualObjects,
                                            imageSize: _resolvedImageSize,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                      Positioned(
                        bottom: 12,
                        right: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.zoom_in,
                                  color: Colors.white, size: 14),
                              SizedBox(width: 4),
                              Text('Tap to expand',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 11)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Metadata & Detected Text Sheet
          Expanded(
            flex: 4,
            child: Container(
              width: double.infinity,
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                boxShadow: [
                  BoxShadow(
                    color: Color(0x0C000000),
                    blurRadius: 16,
                    offset: Offset(0, -4),
                  ),
                ],
              ),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Title & Meta info
                  Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${widget.fileType ?? 'JPG'} • ${widget.fileSize ?? '2.1 MB'} • ${widget.date ?? 'Recent'}',
                    style: const TextStyle(
                        fontSize: 12, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),

                  if (_hasPendingIndex ||
                      _indexingStatus == 'failed' ||
                      _indexingError != null) ...[
                    _buildIndexingStatus(),
                    const SizedBox(height: 10),
                  ],

                  // Detected Text Pill Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF08A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome,
                                size: 12, color: Color(0xFF854D0E)),
                            SizedBox(width: 4),
                            Text(
                              'Detected Text',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF854D0E),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _copyText,
                        icon: const Icon(Icons.copy, size: 14),
                        label:
                            const Text('Copy', style: TextStyle(fontSize: 12)),
                        style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),

                  // Extracted entities chips (when present)
                  if (entitiesList.isNotEmpty) ...[
                    SizedBox(
                      height: 30,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: entitiesList.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (context, idx) {
                          final e = entitiesList[idx];
                          return Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppTheme.primary.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                  color:
                                      AppTheme.primary.withValues(alpha: 0.2)),
                            ),
                            child: Text(
                              '${e.key}: ${e.value}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.primary,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],

                  // Extracted text, QR & Relationships scroll region
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_exportedPdf != null) ...[
                            ExportedPdfBanner(
                              pdf: _exportedPdf!,
                              onOpen: _openExportedPdf,
                              onShare: _shareExportedPdf,
                              onDismiss: () =>
                                  setState(() => _exportedPdf = null),
                            ),
                            const SizedBox(height: 10),
                          ],
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: AppTheme.border),
                            ),
                            child: cleanExtracted.isNotEmpty
                                ? Text(
                                    cleanExtracted,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: AppTheme.textPrimary,
                                      height: 1.4,
                                    ),
                                  )
                                : const Text(
                                    'No OCR text extracted from this document.',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: AppTheme.textMuted,
                                        fontStyle: FontStyle.italic),
                                  ),
                          ),
                          if (_currentQrPayload.trim().isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFEFF6FF),
                                borderRadius: BorderRadius.circular(10),
                                border:
                                    Border.all(color: const Color(0xFFBFDBFE)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.qr_code_2_rounded,
                                      color: AppTheme.primary, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _currentQrPayload.trim(),
                                      style: const TextStyle(
                                          fontSize: 12,
                                          color: AppTheme.textPrimary,
                                          fontWeight: FontWeight.w500),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.copy,
                                        size: 16, color: AppTheme.primary),
                                    tooltip: 'Copy QR payload',
                                    constraints: const BoxConstraints(),
                                    padding: const EdgeInsets.all(4),
                                    onPressed: () {
                                      Clipboard.setData(ClipboardData(
                                          text: _currentQrPayload.trim()));
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                            content: Text(
                                                'QR payload copied to clipboard')),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (_currentStegoPayload.trim().isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFECFDF5),
                                borderRadius: BorderRadius.circular(10),
                                border:
                                    Border.all(color: const Color(0xFFA7F3D0)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.lock_open_rounded,
                                      color: Color(0xFF059669), size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Hidden Steganography Text (LSB)',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            color: Color(0xFF065F46),
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _currentStegoPayload.trim(),
                                          style: const TextStyle(
                                            fontSize: 12.5,
                                            color: AppTheme.textPrimary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (upiPayments.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: upiPayments.take(2).map((payment) {
                                final recipient =
                                    payment.payeeName ?? 'unverified recipient';
                                return OutlinedButton.icon(
                                  onPressed: () => showUpiPaymentConfirmation(
                                      context, payment),
                                  icon: const Icon(Icons.payments_outlined),
                                  label: Text('Review payment to $recipient'),
                                );
                              }).toList(),
                            ),
                          ],
                          if (widget.imageId != null) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                const Icon(Icons.link_rounded,
                                    size: 15, color: AppTheme.textSecondary),
                                const SizedBox(width: 5),
                                const Text(
                                  'Related Documents',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.textPrimary),
                                ),
                                const Spacer(),
                                if (_relationshipsError != null)
                                  TextButton(
                                    onPressed: _loadRelationships,
                                    child: const Text('Retry',
                                        style: TextStyle(fontSize: 11.5)),
                                  ),
                              ],
                            ),
                            if (_loadingRelationships)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8),
                                child: Center(
                                    child: SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2))),
                              )
                            else if (_relationshipsError != null)
                              Text(_relationshipsError!,
                                  style: const TextStyle(
                                      fontSize: 11.5, color: AppTheme.error))
                            else if (_relatedDocs.isEmpty)
                              const Text(
                                'No related documents found.',
                                style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.textMuted,
                                    fontStyle: FontStyle.italic),
                              )
                            else
                              Column(
                                children: _relatedDocs
                                    .map(
                                      (rel) => ListTile(
                                        dense: true,
                                        contentPadding: EdgeInsets.zero,
                                        leading: const Icon(
                                            Icons.description_outlined,
                                            color: AppTheme.primary,
                                            size: 18),
                                        title: Text(rel.imageName,
                                            style: const TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600)),
                                        subtitle: Text(
                                            '${rel.readableType} (${rel.evidence})',
                                            style:
                                                const TextStyle(fontSize: 11)),
                                        trailing: const Icon(
                                            Icons.chevron_right,
                                            size: 18),
                                        onTap: () {
                                          Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  DocumentDetailScreen(
                                                imageId: rel.imageId,
                                                title: rel.imageName,
                                                imageUrl: rel.imageUrl,
                                                extractedText: rel.reason,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    )
                                    .toList(),
                              ),
                          ],
                          if (widget.imageId != null)
                            _buildDocumentToolsSection(),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Action Buttons Row
                  Row(
                    children: [
                      if (widget.imageId != null) ...[
                        Expanded(
                          child: SizedBox(
                            height: 46,
                            child: OutlinedButton.icon(
                              onPressed: _exportingPdf ? null : _exportPdf,
                              icon: _exportingPdf
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : const Icon(Icons.picture_as_pdf_outlined,
                                      size: 18),
                              label: Text(
                                  _exportingPdf ? 'Exporting...' : 'Export PDF',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppTheme.primary,
                                side: const BorderSide(color: AppTheme.primary),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: SizedBox(
                          height: 46,
                          child: ElevatedButton(
                            onPressed: _openFullscreenViewer,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primary,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                            child: const Text(
                              'Open in Viewer',
                              style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
