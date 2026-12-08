import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../models/search_result.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/connection_error_view.dart';
import '../widgets/search_result_card.dart';
import 'auth_screen.dart';
import 'document_detail_screen.dart';

class SearchTab extends StatefulWidget {
  final String? initialQuery;

  const SearchTab({super.key, this.initialQuery});

  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab> {
  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();

  List<SearchResult> _allResults = [];
  bool _loading = false;
  String? _errorMessage;
  bool _isConnectionError = false;
  bool _isServerError = false;
  String _activeFilter =
      'All Files'; // 'All Files', 'Text', 'Images', 'QR & Barcode'

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery != null && widget.initialQuery!.isNotEmpty) {
      _searchController.text = widget.initialQuery!;
      _performSearch(widget.initialQuery!);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void setQueryAndSearch(String query) {
    _searchController.text = query;
    _performSearch(query);
  }

  Future<void> _performSearch(String query) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty && _activeFilter != 'Crowd') return;

    setState(() {
      _loading = true;
      _errorMessage = null;
      _isConnectionError = false;
      _isServerError = false;
    });

    try {
      final res = _activeFilter == 'Visual AI'
          ? await _api.searchVisualRegions(cleanQuery)
          : _activeFilter == 'QR & Barcode'
              ? await _api.searchQrPayloads(cleanQuery)
              : _activeFilter == 'Person'
                  ? await _api.searchPerson(cleanQuery)
                  : _activeFilter == 'Location'
                      ? await _api.searchGeo(cleanQuery)
                      : _activeFilter == 'Crowd'
                          ? await _api.searchCrowd(
                              minPeople: int.tryParse(cleanQuery) ?? 2,
                            )
                          : await _api.search(cleanQuery);
      if (mounted) {
        setState(() {
          _allResults = res.results;
          if (_allResults.isEmpty) {
            _errorMessage = _activeFilter == 'Visual AI'
                ? 'No indexed visual region matched. If this image was just added, wait for indexing to finish and retry.'
                : res.message.isNotEmpty
                    ? res.message
                    : 'No matching documents found.';
          }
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
    } on BackendConnectionException catch (e) {
      if (mounted) {
        setState(() {
          _isConnectionError = true;
          _isServerError = false;
          _errorMessage = e.message;
          _allResults = [];
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isConnectionError = false;
          _isServerError = true;
          _errorMessage = ApiService.cleanErrorMessage(e);
          _allResults = [];
        });
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  List<SearchResult> get _filteredResults {
    if (_activeFilter == 'All Files') return _allResults;
    if (_activeFilter == 'Text') {
      return _allResults.where((r) => r.matchedText.isNotEmpty).toList();
    }
    if (_activeFilter == 'Images') {
      return _allResults
          .where((r) => !r.imageName.toLowerCase().endsWith('.pdf'))
          .toList();
    }
    if (_activeFilter == 'QR & Barcode') {
      return _allResults
          .where((r) =>
              r.qrPayload.isNotEmpty ||
              r.visualObjects.any((v) => v.type == 'qr_code'))
          .toList();
    }
    if (_activeFilter == 'Visual AI') {
      return _allResults
          .where((r) =>
              r.searchType == 'visual' ||
              r.searchType == 'multimodal' ||
              r.hasVisualObjects)
          .toList();
    }
    return _allResults;
  }

  Future<void> _pickAndSearchFace() async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() {
        _activeFilter = 'Face Match';
        _loading = true;
        _errorMessage = null;
        _isConnectionError = false;
        _isServerError = false;
      });
      final res = await _api.searchFaceByBytes(bytes, file.name);
      if (mounted) {
        setState(() {
          _allResults = res.results;
          if (_allResults.isEmpty) {
            _errorMessage = res.message.isNotEmpty
                ? res.message
                : 'No matching faces found in your gallery.';
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isServerError = true;
          _errorMessage = ApiService.cleanErrorMessage(e);
          _allResults = [];
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes <= 0) return 'Size unknown';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  void _openDetail(SearchResult result) {
    final isPdf = result.imageName.toLowerCase().endsWith('.pdf');
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DocumentDetailScreen(
          imageId: result.id > 0 ? result.id : null,
          title: result.imageName,
          imageUrl: result.imageUrl,
          extractedText: result.matchedText,
          qrPayload: result.qrPayload,
          indexingStatus: result.indexingStatus,
          visualObjects: result.visualObjects,
          entities: result.entities,
          fileType: isPdf ? 'PDF DOCUMENT' : 'IMAGE',
          fileSize: _formatFileSize(result.fileSizeBytes),
          date: result.primaryDate.isNotEmpty ? result.primaryDate : 'Indexed',
          imageWidth: result.imageWidth > 0 ? result.imageWidth : null,
          imageHeight: result.imageHeight > 0 ? result.imageHeight : null,
          onDeleted: () {
            if (mounted) {
              setState(() {
                _allResults.removeWhere((r) => r.id == result.id);
              });
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      body: SafeArea(
        child: Column(
          children: [
            // Top Search Bar
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              color: Colors.white,
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary),
                          textInputAction: TextInputAction.search,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (q) => _performSearch(q),
                          decoration: InputDecoration(
                            hintText: 'Search text, documents, or QR...',
                            prefixIcon: const Icon(Icons.search_rounded,
                                size: 22, color: AppTheme.primary),
                            suffixIcon: _searchController.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close_rounded,
                                        size: 18),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() {
                                        _allResults = [];
                                        _errorMessage = null;
                                        _isConnectionError = false;
                                        _isServerError = false;
                                      });
                                    },
                                  )
                                : null,
                            fillColor: const Color(0xFFF8FAFC),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide:
                                  const BorderSide(color: AppTheme.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide:
                                  const BorderSide(color: AppTheme.border),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Search button icon
                      Container(
                        decoration: BoxDecoration(
                          color: AppTheme.primary,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: IconButton(
                          icon: const Icon(Icons.search_rounded,
                              color: Colors.white, size: 22),
                          onPressed: () =>
                              _performSearch(_searchController.text),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Filter Pills Row (Screen 3)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildFilterPill('All Files'),
                        _buildFilterPill('Text'),
                        _buildFilterPill('Images'),
                        _buildFilterPill('QR & Barcode'),
                        _buildFilterPill('Visual AI'),
                        _buildFilterPill('Person'),
                        _buildFilterPill('Location'),
                        _buildFilterPill('Crowd'),
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: const Text('Face Match'),
                            selected: _activeFilter == 'Face Match',
                            onSelected: (_) => _pickAndSearchFace(),
                            selectedColor: AppTheme.primary,
                            labelStyle: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: _activeFilter == 'Face Match'
                                  ? Colors.white
                                  : AppTheme.textSecondary,
                            ),
                            backgroundColor: const Color(0xFFF1F5F9),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: BorderSide.none,
                            ),
                            showCheckmark: false,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Content / Results Body
            Expanded(
              child: _loading
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: AppTheme.primary),
                          SizedBox(height: 14),
                          Text('Scanning multi-modal index...',
                              style: TextStyle(
                                  color: AppTheme.textSecondary, fontSize: 13)),
                        ],
                      ),
                    )
                  : _isConnectionError
                      ? ConnectionErrorView(
                          customMessage: _errorMessage,
                          onRetry: () => _performSearch(_searchController.text),
                        )
                      : _isServerError
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.error_outline_rounded,
                                      size: 48,
                                      color: Color(0xFFDC2626),
                                    ),
                                    const SizedBox(height: 12),
                                    const Text(
                                      'Search Error',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      _errorMessage ??
                                          'Search failed on the server.',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          fontSize: 13,
                                          color: AppTheme.textSecondary),
                                    ),
                                    const SizedBox(height: 16),
                                    ElevatedButton.icon(
                                      onPressed: () => _performSearch(
                                          _searchController.text),
                                      icon: const Icon(Icons.refresh_rounded,
                                          size: 18),
                                      label: const Text('Retry'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : _filteredResults.isNotEmpty
                              ? ListView.builder(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 14, 16, 24),
                                  itemCount: _filteredResults.length,
                                  itemBuilder: (context, index) {
                                    final item = _filteredResults[index];
                                    return SearchResultCard(
                                      result: item,
                                      searchQuery:
                                          _searchController.text.trim(),
                                      onTap: () => _openDetail(item),
                                    );
                                  },
                                )
                              : Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(32),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.search_off_rounded,
                                          size: 56,
                                          color: AppTheme.textMuted
                                              .withValues(alpha: 0.6),
                                        ),
                                        const SizedBox(height: 16),
                                        Text(
                                          _errorMessage ??
                                              'Search your documents',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w700,
                                            color: AppTheme.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          _activeFilter == 'Visual AI'
                                              ? 'No visual match was returned. Confirm indexing finished, then retry or search All Files.'
                                              : _activeFilter == 'QR & Barcode'
                                                  ? 'No matching decoded QR or barcode content was found.'
                                                  : 'Find receipts, invoices, identity cards, certificates, or text notes.',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                              fontSize: 13,
                                              color: AppTheme.textSecondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterPill(String title) {
    final isSelected = _activeFilter == title;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: () {
          final shouldSearch = title == 'Visual AI' ||
              title == 'QR & Barcode' ||
              title == 'Person' ||
              title == 'Location' ||
              title == 'Crowd' ||
              _activeFilter == 'QR & Barcode';
          setState(() => _activeFilter = title);
          final q = _searchController.text.trim();
          if (title == 'Crowd' || (shouldSearch && q.isNotEmpty)) {
            _performSearch(q);
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: isSelected ? AppTheme.primary : const Color(0xFFF1F5F9),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isSelected ? AppTheme.primary : AppTheme.border,
            ),
          ),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              color: isSelected ? Colors.white : AppTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
