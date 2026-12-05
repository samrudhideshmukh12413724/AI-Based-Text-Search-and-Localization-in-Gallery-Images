import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../models/search_result.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'auth_screen.dart';
import 'document_detail_screen.dart';

class CameraScanScreen extends StatefulWidget {
  final Future<XFile?> Function(ImageSource source)? testPickImage;

  const CameraScanScreen({super.key, this.testPickImage});

  @override
  State<CameraScanScreen> createState() => _CameraScanScreenState();
}

class _CameraScanScreenState extends State<CameraScanScreen> {
  final ImagePicker _picker = ImagePicker();
  final ApiService _api = ApiService();
  bool _processing = false;
  String? _statusText;

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return 'Unknown size';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _uploadBytesAndOpenDetail(
    List<int> bytes,
    String fallbackFilename,
    String sourceLabel,
  ) async {
    final res = await _api.uploadImageBytes(bytes, fallbackFilename);
    if (!mounted) return;

    final doc = (res['document'] is Map<String, dynamic>)
        ? (res['document'] as Map<String, dynamic>)
        : res;

    final rawUrl = (doc['image_url'] as String?) ?? (res['image_url'] as String?) ?? '';
    if (rawUrl.trim().isEmpty) {
      throw const ApiException('Upload completed without a valid image URL from the server.');
    }

    final fullUrl = rawUrl.startsWith('http') ? rawUrl : '${ApiService.baseUrl}$rawUrl';
    final fullText = (doc['extracted_text'] as String?) ??
        (res['extracted_text'] as String?) ??
        (res['text'] as String?) ??
        '';
    final imageName = (doc['image_name'] as String?) ??
        (res['image_name'] as String?) ??
        fallbackFilename;
    final sizeBytes = (res['file_size_bytes'] as num?)?.toInt() ?? bytes.length;
    final rawFormat = (res['file_format'] as String?) ?? '';
    final primaryDate = (res['primary_date'] as String?) ?? '';
    final rawEntities = (doc['entities'] as Map<String, dynamic>?) ??
        (res['entities'] as Map<String, dynamic>?);
    final rawVisuals = (doc['visual_objects'] as List<dynamic>?) ??
        (res['visual_objects'] as List<dynamic>?) ??
        const [];
    final visualObjects = rawVisuals
        .whereType<Map<String, dynamic>>()
        .map(VisualObject.fromJson)
        .toList();

    final docId = (doc['id'] as num?)?.toInt() ?? (res['id'] as num?)?.toInt();
    final qrPayload = (doc['qr_payload'] as String?) ?? (res['qr_payload'] as String?);

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => DocumentDetailScreen(
          imageId: docId,
          title: imageName,
          imageUrl: fullUrl,
          extractedText: fullText,
          qrPayload: qrPayload,
          visualObjects: visualObjects,
          entities: rawEntities,
          fileType: rawFormat.isNotEmpty ? '$sourceLabel (${rawFormat.toUpperCase()})' : sourceLabel,
          fileSize: _formatBytes(sizeBytes),
          date: primaryDate.isNotEmpty ? primaryDate : 'Just now',
          imageWidth: (res['image_width'] as num?)?.toInt(),
          imageHeight: (res['image_height'] as num?)?.toInt(),
        ),
      ),
    );
  }

  Future<void> _captureFromCamera() async {
    try {
      setState(() {
        _processing = true;
        _statusText = 'Opening camera...';
      });
      final file = widget.testPickImage != null
          ? await widget.testPickImage!(ImageSource.camera)
          : await _picker.pickImage(
              source: ImageSource.camera,
              maxWidth: 1800,
              maxHeight: 1800,
              imageQuality: 90,
            );
      if (file == null) {
        if (mounted) setState(() => _processing = false);
        return;
      }

      setState(() => _statusText = 'Uploading & Running EasyOCR...');
      final bytes = await file.readAsBytes();
      final fname = file.name.isNotEmpty
          ? file.name
          : 'scan_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await _uploadBytesAndOpenDetail(bytes, fname, 'CAMERA SCAN');
    } on AuthExpiredException catch (e) {
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => AuthScreen(initialNotice: e.message)),
        (route) => false,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _processing = false;
          _statusText = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ApiService.cleanErrorMessage(e, 'Document scan could not be completed. Please retry.')),
            backgroundColor: AppTheme.error,
          ),
        );
      }
    }
  }

  Future<void> _pickFromGallery() async {
    try {
      final file = widget.testPickImage != null
          ? await widget.testPickImage!(ImageSource.gallery)
          : await _picker.pickImage(
              source: ImageSource.gallery,
              maxWidth: 1800,
              maxHeight: 1800,
              imageQuality: 90,
            );
      if (file == null) return;

      setState(() {
        _processing = true;
        _statusText = 'Uploading & Running EasyOCR...';
      });

      final bytes = await file.readAsBytes();
      final fname = file.name.isNotEmpty
          ? file.name
          : 'gallery_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await _uploadBytesAndOpenDetail(bytes, fname, 'GALLERY');
    } on AuthExpiredException catch (e) {
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => AuthScreen(initialNotice: e.message)),
        (route) => false,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _processing = false;
          _statusText = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ApiService.cleanErrorMessage(e, 'Image import could not be completed. Please retry.')),
            backgroundColor: AppTheme.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A), // Dark slate viewfinder background
      body: SafeArea(
        child: Stack(
          children: [
            // Viewfinder Document Target Area
            Center(
              child: Container(
                width: MediaQuery.of(context).size.width * 0.85,
                height: MediaQuery.of(context).size.height * 0.60,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.2), width: 1.5),
                ),
                child: Stack(
                  children: [
                    // Corner targeting brackets
                    _buildCorner(Alignment.topLeft),
                    _buildCorner(Alignment.topRight),
                    _buildCorner(Alignment.bottomLeft),
                    _buildCorner(Alignment.bottomRight),

                    // Center scan guide text
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.document_scanner_outlined,
                            size: 48,
                            color: Colors.white.withValues(alpha: 0.6),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: const Text(
                              'Position document within frame',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Top Bar Controls (Close & Native Capture Info)
            Positioned(
              top: 16,
              left: 20,
              right: 20,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 28, color: Colors.white),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Text(
                      'JPG / PNG / WEBP',
                      style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),

            // Processing Indicator
            if (_processing)
              Container(
                color: Colors.black.withValues(alpha: 0.75),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(color: AppTheme.primary, strokeWidth: 3),
                      const SizedBox(height: 18),
                      Text(
                        _statusText ?? 'Processing document...',
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),

            // Bottom Shutter Controls
            Positioned(
              bottom: 30,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // Gallery icon shortcut
                  IconButton(
                    icon: const Icon(Icons.photo_library_outlined, size: 28, color: Colors.white),
                    tooltip: 'Gallery',
                    onPressed: _processing ? null : _pickFromGallery,
                  ),

                  // Center circular shutter button
                  GestureDetector(
                    onTap: _processing ? null : _captureFromCamera,
                    child: Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 4),
                      ),
                      padding: const EdgeInsets.all(5),
                      child: Container(
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),

                  // Preprocessing pipeline badge
                  IconButton(
                    icon: const Icon(Icons.info_outline_rounded, size: 26, color: Colors.white70),
                    tooltip: 'OCR Pipeline Info',
                    onPressed: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Uploads run server-side EasyOCR, shadow normalization & multi-orientation detection'),
                          duration: Duration(seconds: 2),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCorner(Alignment alignment) {
    const size = 28.0;
    const thickness = 3.5;
    const color = Color(0xFF38BDF8); // Electric Sky Blue

    final isTop = alignment == Alignment.topLeft || alignment == Alignment.topRight;
    final isLeft = alignment == Alignment.topLeft || alignment == Alignment.bottomLeft;

    return Align(
      alignment: alignment,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          border: Border(
            top: isTop ? const BorderSide(color: color, width: thickness) : BorderSide.none,
            bottom: !isTop ? const BorderSide(color: color, width: thickness) : BorderSide.none,
            left: isLeft ? const BorderSide(color: color, width: thickness) : BorderSide.none,
            right: !isLeft ? const BorderSide(color: color, width: thickness) : BorderSide.none,
          ),
        ),
      ),
    );
  }
}
