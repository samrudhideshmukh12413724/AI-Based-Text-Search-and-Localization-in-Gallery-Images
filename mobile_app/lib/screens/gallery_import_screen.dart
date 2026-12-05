import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'auth_screen.dart';

class GalleryImportScreen extends StatefulWidget {
  final Future<List<PlatformFile>> Function()? testPickFiles;

  const GalleryImportScreen({super.key, this.testPickFiles});

  @override
  State<GalleryImportScreen> createState() => _GalleryImportScreenState();
}

class _GalleryImportScreenState extends State<GalleryImportScreen> {
  final ApiService _api = ApiService();
  List<PlatformFile> _pickedFiles = [];
  final Set<int> _selectedIndices = {};
  bool _importing = false;
  String? _statusText;
  String? _errorSummary;

  @override
  void initState() {
    super.initState();
    // Auto-open file picker initially so user can choose gallery items
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadFromDevice();
    });
  }

  Future<void> _loadFromDevice() async {
    try {
      final List<PlatformFile> files;
      if (widget.testPickFiles != null) {
        files = await widget.testPickFiles!();
      } else {
        final res = await FilePicker.pickFiles(
          allowMultiple: true,
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
          withData: true,
        );
        files = res?.files ?? [];
      }
      if (files.isNotEmpty) {
        setState(() {
          _pickedFiles = files;
          _errorSummary = null;
          _selectedIndices.clear();
          for (int i = 0; i < _pickedFiles.length; i++) {
            _selectedIndices.add(i);
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorSummary = ApiService.cleanErrorMessage(e, 'Could not open image picker.');
        });
      }
    }
  }

  Future<void> _importSelected() async {
    if (_selectedIndices.isEmpty) return;

    final sortedIdx = _selectedIndices.toList()..sort();
    final selectedFiles = sortedIdx.map((i) => _pickedFiles[i]).toList();

    setState(() {
      _importing = true;
      _errorSummary = null;
      _statusText = 'Importing ${selectedFiles.length} image(s)...';
    });

    int successCount = 0;
    int failedCount = 0;
    String? lastError;

    for (int i = 0; i < selectedFiles.length; i++) {
      final file = selectedFiles[i];
      if (file.bytes == null || file.bytes!.isEmpty) {
        failedCount++;
        lastError = '${file.name}: empty or unreadable file bytes.';
        continue;
      }
      if (mounted) {
        setState(() => _statusText = 'Uploading & queuing ${i + 1} of ${selectedFiles.length} (${file.name})...');
      }
      try {
        await _api.uploadImageBytes(file.bytes!, file.name, asyncProcessing: true);
        successCount++;
      } on AuthExpiredException catch (e) {
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => AuthScreen(initialNotice: e.message)),
          (route) => false,
        );
        return;
      } catch (e) {
        failedCount++;
        lastError = '${file.name}: ${ApiService.cleanErrorMessage(e)}';
      }
    }

    if (!mounted) return;
    setState(() {
      _importing = false;
      _statusText = null;
      if (failedCount > 0) {
        _errorSummary = lastError ?? '$failedCount file(s) failed to upload.';
      }
    });

    if (successCount > 0 && failedCount == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Queued $successCount document(s) for EasyOCR & embedding indexing.'),
          backgroundColor: AppTheme.success,
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.of(context).pop(true);
    } else if (successCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Queued $successCount document(s), $failedCount failed: ${lastError ?? ''}'),
          backgroundColor: const Color(0xFFD97706),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.of(context).pop(true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Import failed: ${lastError ?? 'No documents could be uploaded.'}'),
          backgroundColor: AppTheme.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text('Import from Gallery', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_photo_alternate_outlined),
            tooltip: 'Pick more images',
            onPressed: _loadFromDevice,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Selection action bar (replaces non-functional Recent/Albums tabs)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.photo_library_outlined, size: 16, color: AppTheme.textSecondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${_pickedFiles.length} image(s) • JPG, PNG, WEBP only',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textSecondary),
                    ),
                  ),
                  if (_pickedFiles.isNotEmpty) ...[
                    TextButton(
                      onPressed: () {
                        setState(() {
                          for (int i = 0; i < _pickedFiles.length; i++) {
                            _selectedIndices.add(i);
                          }
                        });
                      },
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      child: const Text('Select All', style: TextStyle(fontSize: 12)),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _selectedIndices.clear()),
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      child: const Text('Clear', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                    ),
                  ],
                ],
              ),
            ),
            if (_errorSummary != null)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFFECACA)),
                ),
                child: Text(
                  _errorSummary!,
                  style: const TextStyle(fontSize: 12, color: AppTheme.error, fontWeight: FontWeight.w500),
                ),
              ),

            // Image Grid with Checkmark Selectors
            Expanded(
              child: _pickedFiles.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.photo_library_outlined, size: 54, color: AppTheme.textMuted.withValues(alpha: 0.7)),
                          const SizedBox(height: 14),
                          const Text(
                            'No documents selected yet',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textSecondary),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Tap the button below to pick images or documents',
                            style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
                          ),
                          const SizedBox(height: 18),
                          ElevatedButton.icon(
                            onPressed: _loadFromDevice,
                            icon: const Icon(Icons.add_photo_alternate, size: 18),
                            label: const Text('Select Photos'),
                          ),
                        ],
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                        childAspectRatio: 0.95,
                      ),
                      itemCount: _pickedFiles.length,
                      itemBuilder: (context, index) {
                        final file = _pickedFiles[index];
                        final isSelected = _selectedIndices.contains(index);
                        final isPdf = file.name.toLowerCase().endsWith('.pdf');

                        return GestureDetector(
                          onTap: () {
                            setState(() {
                              if (isSelected) {
                                _selectedIndices.remove(index);
                              } else {
                                _selectedIndices.add(index);
                              }
                            });
                          },
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              // Image thumbnail preview
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF1F5F9),
                                    border: Border.all(
                                      color: isSelected ? AppTheme.primary : AppTheme.border,
                                      width: isSelected ? 2.5 : 1,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: file.bytes != null && !isPdf
                                      ? Image.memory(
                                          file.bytes!,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => const Center(
                                            child: Icon(
                                              Icons.broken_image_outlined,
                                              size: 28,
                                              color: AppTheme.textMuted,
                                            ),
                                          ),
                                        )
                                      : Center(
                                          child: Icon(
                                            isPdf ? Icons.picture_as_pdf_outlined : Icons.insert_drive_file_outlined,
                                            size: 32,
                                            color: isPdf ? const Color(0xFFDC2626) : AppTheme.primary,
                                          ),
                                        ),
                                ),
                              ),
                              // Circular selection badge on top-right
                              Positioned(
                                top: 6,
                                right: 6,
                                child: Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: isSelected ? AppTheme.primary : Colors.black.withValues(alpha: 0.35),
                                    border: Border.all(color: Colors.white, width: 2),
                                  ),
                                  child: isSelected
                                      ? const Icon(Icons.check, size: 14, color: Colors.white)
                                      : null,
                                ),
                              ),
                              // File name badge at bottom
                              Positioned(
                                bottom: 0,
                                left: 0,
                                right: 0,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.55),
                                    borderRadius: const BorderRadius.vertical(bottom: Radius.circular(11)),
                                  ),
                                  child: Text(
                                    file.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w500),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),

            // Bottom Action Bar: "X selected" and [Import] button
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.white,
                border: const Border(top: BorderSide(color: AppTheme.border)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 10,
                    offset: const Offset(0, -3),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _importing && _statusText != null
                          ? _statusText!
                          : '${_selectedIndices.length} selected',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Spacer(),
                  ElevatedButton(
                    onPressed: (_selectedIndices.isNotEmpty && !_importing) ? _importSelected : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: _importing
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Text(
                            'Import',
                            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
