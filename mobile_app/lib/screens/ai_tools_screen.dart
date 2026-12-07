import 'dart:convert';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'auth_screen.dart';

class AiToolsScreen extends StatefulWidget {
  final int? initialDocumentId;
  final String? initialDocumentText;

  const AiToolsScreen({
    super.key,
    this.initialDocumentId,
    this.initialDocumentText,
  });

  @override
  State<AiToolsScreen> createState() => _AiToolsScreenState();
}

class _AiToolsScreenState extends State<AiToolsScreen> {
  final ApiService _api = ApiService();
  final TextEditingController _queryController = TextEditingController();
  final TextEditingController _textController = TextEditingController();

  String _selectedTool = 'instruction';
  bool _loading = false;
  String? _error;
  Map<String, dynamic>? _result;

  static const List<({String id, String label, String hint, IconData icon})>
      _tools = [
    (
      id: 'instruction',
      label: 'Instruction Search',
      hint: 'e.g., Find scholarship receipts excluding hostel fees',
      icon: Icons.rule_folder_outlined,
    ),
    (
      id: 'change',
      label: 'Compare Changes',
      hint: 'e.g., timetable exam schedule changes',
      icon: Icons.compare_arrows_rounded,
    ),
    (
      id: 'study',
      label: 'Study Questions',
      hint: 'e.g., What are the main formulas or dates?',
      icon: Icons.quiz_outlined,
    ),
    (
      id: 'desk',
      label: 'Search Desk',
      hint: 'Query to highlight alongside document summary',
      icon: Icons.manage_search_rounded,
    ),
    (
      id: 'expert',
      label: 'Rule Helper',
      hint: 'Optional problem query (e.g., missing signature or total)',
      icon: Icons.psychology_outlined,
    ),
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialDocumentText != null &&
        widget.initialDocumentText!.isNotEmpty) {
      _textController.text = widget.initialDocumentText!;
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    _textController.dispose();
    super.dispose();
  }

  ({String id, String label, String hint, IconData icon}) get _currentTool =>
      _tools.firstWhere((t) => t.id == _selectedTool);

  bool get _needsOptionalText =>
      _selectedTool == 'study' ||
      _selectedTool == 'desk' ||
      _selectedTool == 'expert';

  Future<void> _runSelectedTool() async {
    final q = _queryController.text.trim();
    final docText = _textController.text.trim();

    if ((_selectedTool == 'instruction' ||
            _selectedTool == 'change' ||
            _selectedTool == 'study') &&
        q.isEmpty) {
      setState(() {
        _error = 'Please enter a query or question first.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _result = null;
    });

    try {
      Map<String, dynamic> data;
      switch (_selectedTool) {
        case 'instruction':
          data = await _api.searchByInstruction(q);
          break;
        case 'change':
          data = await _api.searchChangeAware(q);
          break;
        case 'study':
          data = await _api.educationalSemanticSearch(
            q,
            documentId: widget.initialDocumentId,
            text: docText.isNotEmpty ? docText : null,
          );
          break;
        case 'desk':
          data = await _api.searchDeskAnalysis(
            documentId: widget.initialDocumentId,
            text: docText.isNotEmpty ? docText : null,
            searchQuery: q.isNotEmpty ? q : null,
          );
          break;
        case 'expert':
          data = await _api.expertDiagnose(
            documentId: widget.initialDocumentId,
            text: docText.isNotEmpty ? docText : null,
            problemQuery: q.isNotEmpty ? q : null,
          );
          break;
        default:
          data = {};
      }
      if (!mounted) return;
      setState(() {
        _result = data;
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
        _error = ApiService.cleanErrorMessage(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text(
          'AI Document Tools',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _tools.map((tool) {
                  final selected = tool.id == _selectedTool;
                  return ChoiceChip(
                    avatar: Icon(
                      tool.icon,
                      size: 16,
                      color: selected ? Colors.white : AppTheme.primary,
                    ),
                    label: Text(tool.label),
                    selected: selected,
                    selectedColor: AppTheme.primary,
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : AppTheme.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 12.5,
                    ),
                    onSelected: (_) {
                      setState(() {
                        _selectedTool = tool.id;
                        _error = null;
                        _result = null;
                      });
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppTheme.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _currentTool.label,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _queryController,
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: _currentTool.hint,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if (_needsOptionalText) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _textController,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Document text (optional if using vault)',
                          hintText:
                              'Paste document text or leave blank to use indexed vault documents',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: _loading ? null : _runSelectedTool,
                      icon: _loading
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Icon(_currentTool.icon, size: 18),
                      label: Text(_loading ? 'Running...' : 'Run Analysis'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppTheme.error, fontSize: 12.5),
                  ),
                ),
              ],
              if (_result != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Backend Output',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SelectableText(
                        const JsonEncoder.withIndent('  ').convert(_result),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                          color: AppTheme.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
