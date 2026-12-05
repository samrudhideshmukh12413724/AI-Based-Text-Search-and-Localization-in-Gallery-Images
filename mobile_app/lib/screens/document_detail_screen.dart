import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/search_result.dart';
import '../services/api_service.dart';
import '../services/pdf_export_service.dart';
import '../theme/app_theme.dart';
import '../widgets/bounding_box_painter.dart';
import '../widgets/exported_pdf_banner.dart';
import 'auth_screen.dart';

class DocumentDetailScreen extends StatefulWidget {
  final int? imageId;
  final String title;
  final String imageUrl;
  final String extractedText;
  final String? qrPayload;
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

  @override
  void initState() {
    super.initState();
    _initImageSize();
    if (widget.imageId != null) {
      _loadRelationships();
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
          MaterialPageRoute(builder: (_) => AuthScreen(initialNotice: e.message)),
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
        content: Text('Permanently remove "${widget.title}" from your vault and search indexes?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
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
          MaterialPageRoute(builder: (_) => AuthScreen(initialNotice: e.message)),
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
          content: Text('Searchable PDF ready (${saved.formattedSizeKb} KB) · Saved to ${saved.displayLocation}'),
        ),
      );
    } on AuthExpiredException catch (e) {
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => AuthScreen(initialNotice: e.message)),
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
          SnackBar(content: Text(ApiService.cleanErrorMessage(e)), backgroundColor: AppTheme.error),
        );
      }
    }
  }

  Future<void> _shareExportedPdf() async {
    final pdf = _exportedPdf;
    if (pdf == null) return;
    try {
      await PdfExportService.sharePdf(pdf.filePath, title: 'Share ${pdf.fileName}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiService.cleanErrorMessage(e)), backgroundColor: AppTheme.error),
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
      final provider = NetworkImage(widget.imageUrl, headers: ApiService.authHeaders);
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
        return const Center(child: CircularProgressIndicator(color: AppTheme.primary));
      },
      errorBuilder: (_, __, ___) => Center(
        child: Icon(
          darkPlaceholder ? Icons.broken_image : Icons.insert_drive_file_outlined,
          size: 64,
          color: darkPlaceholder ? Colors.white54 : AppTheme.primary,
        ),
      ),
    );
  }

  List<MapEntry<String, String>> _extractDisplayEntities() {
    final out = <MapEntry<String, String>>[];
    final ents = widget.entities;
    if (ents == null || ents.isEmpty) return out;
    const skipKeys = {'total_entities', 'has_entities', 'qr_metadata'};
    ents.forEach((k, v) {
      if (skipKeys.contains(k) || v == null) return;
      if (v is List) {
        final vals = v.map((e) => e?.toString().trim() ?? '').where((s) => s.isNotEmpty).toList();
        if (vals.isNotEmpty) {
          out.add(MapEntry(k.replaceAll('_', ' ').toUpperCase(), vals.take(3).join(', ')));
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
    Clipboard.setData(ClipboardData(text: widget.extractedText));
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
                      Center(child: _buildDocumentImage(BoxFit.contain, darkPlaceholder: true)),
                      if (_showBoxes && widget.visualObjects.isNotEmpty)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: BoundingBoxOverlayPainter(
                                visualObjects: widget.visualObjects,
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

  @override
  Widget build(BuildContext context) {
    final cleanExtracted = widget.extractedText.trim();
    final entitiesList = _extractDisplayEntities();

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
              _showBoxes ? Icons.highlight_rounded : Icons.highlight_off_rounded,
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
                  : const Icon(Icons.delete_outline_rounded, color: AppTheme.error),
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
                                  Center(child: _buildDocumentImage(BoxFit.contain, darkPlaceholder: false)),
                                  if (_showBoxes && widget.visualObjects.isNotEmpty)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter: BoundingBoxOverlayPainter(
                                            visualObjects: widget.visualObjects,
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
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.zoom_in, color: Colors.white, size: 14),
                              SizedBox(width: 4),
                              Text('Tap to expand', style: TextStyle(color: Colors.white, fontSize: 11)),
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
                    style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),

                  // Detected Text Pill Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF08A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome, size: 12, color: Color(0xFF854D0E)),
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
                        label: const Text('Copy', style: TextStyle(fontSize: 12)),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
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
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppTheme.primary.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppTheme.primary.withValues(alpha: 0.2)),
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
                              onDismiss: () => setState(() => _exportedPdf = null),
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
                                    style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted, fontStyle: FontStyle.italic),
                                  ),
                          ),
                          if ((widget.qrPayload ?? '').trim().isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFEFF6FF),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFFBFDBFE)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.qr_code_2_rounded, color: AppTheme.primary, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      widget.qrPayload!.trim(),
                                      style: const TextStyle(fontSize: 12, color: AppTheme.textPrimary, fontWeight: FontWeight.w500),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.copy, size: 16, color: AppTheme.primary),
                                    tooltip: 'Copy QR payload',
                                    constraints: const BoxConstraints(),
                                    padding: const EdgeInsets.all(4),
                                    onPressed: () {
                                      Clipboard.setData(ClipboardData(text: widget.qrPayload!.trim()));
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(content: Text('QR payload copied to clipboard')),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (widget.imageId != null) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                const Icon(Icons.link_rounded, size: 15, color: AppTheme.textSecondary),
                                const SizedBox(width: 5),
                                const Text(
                                  'Related Documents',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
                                ),
                                const Spacer(),
                                if (_relationshipsError != null)
                                  TextButton(
                                    onPressed: _loadRelationships,
                                    child: const Text('Retry', style: TextStyle(fontSize: 11.5)),
                                  ),
                              ],
                            ),
                            if (_loadingRelationships)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8),
                                child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                              )
                            else if (_relationshipsError != null)
                              Text(_relationshipsError!, style: const TextStyle(fontSize: 11.5, color: AppTheme.error))
                            else if (_relatedDocs.isEmpty)
                              const Text(
                                'No related documents found.',
                                style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted, fontStyle: FontStyle.italic),
                              )
                            else
                              Column(
                                children: _relatedDocs
                                    .map(
                                      (rel) => ListTile(
                                        dense: true,
                                        contentPadding: EdgeInsets.zero,
                                        leading: const Icon(Icons.description_outlined, color: AppTheme.primary, size: 18),
                                        title: Text(rel.imageName, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                                        subtitle: Text('${rel.readableType} (${rel.evidence})', style: const TextStyle(fontSize: 11)),
                                        trailing: const Icon(Icons.chevron_right, size: 18),
                                        onTap: () {
                                          Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) => DocumentDetailScreen(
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
                                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.picture_as_pdf_outlined, size: 18),
                              label: Text(_exportingPdf ? 'Exporting...' : 'Export PDF', style: const TextStyle(fontWeight: FontWeight.bold)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppTheme.primary,
                                side: const BorderSide(color: AppTheme.primary),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: const Text(
                              'Open in Viewer',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white),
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
