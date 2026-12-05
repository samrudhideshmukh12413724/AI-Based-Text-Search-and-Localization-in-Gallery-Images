import 'package:flutter/material.dart';
import 'screens/auth_screen.dart';
import 'screens/main_shell.dart';
import 'services/api_service.dart';
import 'theme/app_theme.dart';
import 'widgets/connection_error_view.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ApiService.init();
  runApp(const AiImageSearchApp());
}

class AiImageSearchApp extends StatelessWidget {
  final Widget? homeOverride;

  const AiImageSearchApp({super.key, this.homeOverride});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DocuLens AI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: homeOverride ?? const SessionBootstrapScreen(),
    );
  }
}

class SessionBootstrapScreen extends StatefulWidget {
  const SessionBootstrapScreen({super.key});

  @override
  State<SessionBootstrapScreen> createState() => _SessionBootstrapScreenState();
}

class _SessionBootstrapScreenState extends State<SessionBootstrapScreen> {
  final ApiService _api = ApiService();
  bool _checking = true;
  String? _unreachableMessage;

  @override
  void initState() {
    super.initState();
    _validateInitialSession();
  }

  Future<void> _validateInitialSession() async {
    setState(() {
      _checking = true;
      _unreachableMessage = null;
    });

    await ApiService.getGuestSessionId();

    if (!ApiService.isLoggedIn) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const AuthScreen()),
      );
      return;
    }

    final result = await _api.restoreSession();
    if (!mounted) return;

    switch (result.status) {
      case SessionRestoreStatus.authenticated:
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const MainShell()),
        );
        break;
      case SessionRestoreStatus.unauthenticated:
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const AuthScreen()),
        );
        break;
      case SessionRestoreStatus.expiredOrInvalid:
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => AuthScreen(initialNotice: result.message),
          ),
        );
        break;
      case SessionRestoreStatus.serverUnreachable:
        setState(() {
          _checking = false;
          _unreachableMessage = result.message ??
              'Unable to verify your saved session because the server is unreachable.';
        });
        break;
    }
  }

  Future<void> _signOutToLogin() async {
    await _api.logout();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const AuthScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.document_scanner, size: 44, color: AppTheme.primary),
              SizedBox(height: 16),
              Text(
                'DocuLens AI',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.textPrimary,
                ),
              ),
              SizedBox(height: 16),
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(color: AppTheme.primary, strokeWidth: 2.5),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppTheme.background,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ConnectionErrorView(
                customMessage: _unreachableMessage,
                onRetry: _validateInitialSession,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 28),
              child: SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: _signOutToLogin,
                  child: const Text(
                    'Sign Out & Return to Login',
                    style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textSecondary),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
