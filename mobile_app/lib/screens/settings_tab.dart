import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../services/app_updater_service.dart';
import '../theme/app_theme.dart';
import 'auth_screen.dart';
import 'steganography_lab_screen.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({super.key});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  final ApiService _api = ApiService();
  final TextEditingController _ipController = TextEditingController();
  bool _testingConnection = false;
  bool? _isConnected;
  String? _connectionStatus;

  @override
  void initState() {
    super.initState();
    _ipController.text = ApiService.customIp ?? ApiService.baseUrl;
    _probeConnectionOnLoad();
  }

  Future<void> _probeConnectionOnLoad() async {
    final ok = await _api.checkHealthForUrl(ApiService.baseUrl);
    if (mounted) {
      setState(() {
        _isConnected = ok;
      });
    }
  }

  @override
  void dispose() {
    _ipController.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    setState(() {
      _testingConnection = true;
      _connectionStatus = null;
    });
    try {
      ApiService.setCustomIp(_ipController.text.trim());
      final url = await _api.findWorkingBaseUrl();
      if (!mounted) return;
      setState(() {
        _isConnected = true;
        _connectionStatus = 'Connected successfully to: $url';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnected = false;
        _connectionStatus = 'Connection failed: ${ApiService.cleanErrorMessage(e)}';
      });
    } finally {
      if (mounted) {
        setState(() => _testingConnection = false);
      }
    }
  }

  Future<void> _signOut() async {
    await _api.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('Settings', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          children: [
            // User Profile Card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.border),
              ),
              child: Row(
                children: [
                  const CircleAvatar(
                    radius: 26,
                    backgroundColor: AppTheme.primaryContainer,
                    child: Icon(Icons.person, color: AppTheme.primary, size: 28),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ApiService.currentUsername,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          ApiService.isLoggedIn
                              ? (ApiService.isCurrentUserAdmin
                                  ? 'Administrator'
                                  : ApiService.vaultDisplayLabel)
                              : 'Guest Mode (Isolated Device Vault)',
                          style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton(
                    onPressed: _signOut,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      side: const BorderSide(color: Color(0xFFFECACA)),
                    ),
                    child: Text(
                      ApiService.isLoggedIn ? 'Sign Out' : 'Sign In',
                      style: const TextStyle(fontSize: 12, color: AppTheme.error, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // Server & Network Configuration Card
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Backend Server Connection',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppTheme.textPrimary),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _isConnected == true
                        ? AppTheme.successContainer
                        : (_isConnected == false ? const Color(0xFFFEF2F2) : const Color(0xFFF1F5F9)),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _isConnected == true ? 'Online' : (_isConnected == false ? 'Offline' : 'Checking...'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: _isConnected == true
                          ? const Color(0xFF065F46)
                          : (_isConnected == false ? AppTheme.error : AppTheme.textSecondary),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Server URL / IP',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _ipController,
                    decoration: const InputDecoration(
                      hintText: 'http://98.94.207.213:8000 or https://...trycloudflare.com',
                      prefixIcon: Icon(Icons.dns_rounded, size: 20, color: AppTheme.primary),
                      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _testingConnection ? null : _testConnection,
                      icon: _testingConnection
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                          : const Icon(Icons.electrical_services_rounded, size: 18),
                      label: const Text('Test Connection & Save'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  if (_connectionStatus != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _connectionStatus!,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _isConnected == true ? AppTheme.success : AppTheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // Engine & Security Info Card
            const Text(
              'Multi-Modal Engine',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppTheme.textPrimary),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                children: [
                  const ListTile(
                    leading: Icon(Icons.auto_awesome, color: AppTheme.primary),
                    title: Text('OCR Engine', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                    subtitle: Text('EasyOCR (en/hi/mr) + OpenCV Adaptive Dewarp', style: TextStyle(fontSize: 11.5)),
                  ),
                  const Divider(height: 1, color: AppTheme.border),
                  const ListTile(
                    leading: Icon(Icons.qr_code_scanner, color: AppTheme.primary),
                    title: Text('Visual Object & QR Detector', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                    subtitle: Text('OpenCV QR + CLIP ViT-B/32 Visual Engine', style: TextStyle(fontSize: 11.5)),
                  ),
                  const Divider(height: 1, color: AppTheme.border),
                  ListTile(
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const SteganographyLabScreen(),
                        ),
                      );
                    },
                    leading: const Icon(Icons.verified_user_outlined, color: AppTheme.primary),
                    title: const Text('Steganography Lab (Classroom Demo)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                    subtitle: const Text('Hide & reveal sample LSB messages vs. visible OCR', style: TextStyle(fontSize: 11.5)),
                    trailing: const Icon(Icons.chevron_right_rounded, color: AppTheme.primary),
                  ),
                  const Divider(height: 1, color: AppTheme.border),
                  ListTile(
                    onTap: () => AppUpdaterService.checkAndPromptIfNeeded(
                      context,
                      manual: true,
                    ),
                    leading: const Icon(Icons.system_update_rounded, color: AppTheme.primary),
                    title: const Text('Check for App Updates', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                    subtitle: const Text('Download & install latest DocuLens AI build inside the app', style: TextStyle(fontSize: 11.5)),
                    trailing: const Icon(Icons.chevron_right_rounded, color: AppTheme.primary),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // App Version Footer
            const Center(
              child: Column(
                children: [
                  Text(
                    'DocuLens AI v2.0 Pro',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Intelligent Multi-Modal Document Search Engine',
                    style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}
