import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/search_result.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  final bool isAuthError;
  final bool isConnectionError;
  final bool isTimeout;

  const ApiException(
    this.message, {
    this.statusCode,
    this.isAuthError = false,
    this.isConnectionError = false,
    this.isTimeout = false,
  });

  @override
  String toString() => message;
}

class AuthExpiredException extends ApiException {
  const AuthExpiredException([
    super.message = 'Your session has expired. Please sign in again.',
  ]) : super(statusCode: 401, isAuthError: true);
}

class BackendConnectionException extends ApiException {
  const BackendConnectionException(
    super.message, {
    super.statusCode,
    super.isTimeout = false,
  }) : super(isConnectionError: true);
}

enum SessionRestoreStatus {
  authenticated,
  unauthenticated,
  expiredOrInvalid,
  serverUnreachable,
}

class SessionRestoreResult {
  final SessionRestoreStatus status;
  final String? message;

  const SessionRestoreResult(this.status, [this.message]);
}

class ApiService {
  // Live AWS EC2 Elastic IP Cloud Server fallback (when no custom server URL is configured)
  static const String defaultLiveTunnelUrl = 'http://98.94.207.213:8000';
  static const bool _isDemoBuild =
      bool.fromEnvironment('DOCULENS_DEMO_BUILD', defaultValue: false);
  static const String _demoApiBaseUrl =
      String.fromEnvironment('DOCULENS_DEMO_API_URL');
  static const List<Duration> _healthRetryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 12),
    Duration(seconds: 15),
  ];
  static const Duration _healthRetryBudget = Duration(seconds: 60);

  static const String _prefCustomIpKey = 'doculens_custom_ip';
  static const String _prefGuestSessionKey = 'doculens_guest_session_id';
  static const String _secureJwtKey = 'doculens_auth_jwt';

  static FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  @visibleForTesting
  static http.Client? testHttpClient;

  @visibleForTesting
  static bool allowCustomUrlForTesting = false;

  @visibleForTesting
  static void setSecureStorageForTesting(FlutterSecureStorage storage) {
    _secureStorage = storage;
  }

  static String get _initialBaseUrl {
    if (!_isDemoBuild) {
      return kIsWeb ? 'http://127.0.0.1:8000' : defaultLiveTunnelUrl;
    }

    final demoUri = Uri.tryParse(_demoApiBaseUrl);
    if (demoUri == null || demoUri.scheme != 'http' || demoUri.host.isEmpty) {
      throw StateError(
        'Demo builds require a valid DOCULENS_DEMO_API_URL using HTTP.',
      );
    }
    return _demoApiBaseUrl.replaceAll(RegExp(r'/+$'), '');
  }

  // Primary active URL for physical phone, cloud, and web/local development
  static String _activeBaseUrl = _initialBaseUrl;
  static String? customIp;

  // Multi-User Tenant Authentication State (token persisted in FlutterSecureStorage)
  static String? authToken;
  static Map<String, dynamic>? currentUser;
  static String? _guestSessionId;

  // Live backend health status tracked from actual /health checks
  static bool? lastConnectionOk;
  static String? lastConnectionError;

  static bool get isLoggedIn => authToken != null && authToken!.isNotEmpty;
  static bool get isGuestMode => !isLoggedIn;
  static int get currentUserId =>
      isLoggedIn ? ((currentUser?['id'] as num?)?.toInt() ?? -1) : -1;
  static bool get hasAuthenticatedUserId => isLoggedIn && currentUserId > 0;
  static String get currentUsername => isLoggedIn
      ? (currentUser?['username'] as String? ?? 'Signed In User')
      : 'Guest Vault';
  static bool get isCurrentUserAdmin =>
      isLoggedIn && (currentUser?['is_admin'] as bool? ?? false);
  static String get vaultDisplayLabel => isLoggedIn
      ? (currentUserId > 0 ? 'Vault #$currentUserId' : 'Authenticated Vault')
      : 'Isolated Guest Vault';

  static http.Client get _client => testHttpClient ?? http.Client();

  static void _closeClient(http.Client client) {
    if (testHttpClient == null) {
      client.close();
    }
  }

  static void _clearImageCacheSafely() {
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {
      // Safe no-op in pure unit tests where WidgetsBinding is not initialized.
    }
  }

  @visibleForTesting
  static Future<void> resetStateForTesting() async {
    authToken = null;
    currentUser = null;
    _guestSessionId = null;
    customIp = null;
    allowCustomUrlForTesting = false;
    _activeBaseUrl = _initialBaseUrl;
    lastConnectionOk = null;
    lastConnectionError = null;
  }

  /// Initialize API service state from SharedPreferences and FlutterSecureStorage on launch.
  static Future<void> init() async {
    try {
      if (_isDemoBuild) {
        customIp = null;
        _activeBaseUrl = _initialBaseUrl;
      } else {
        final prefs = await SharedPreferences.getInstance();
        final savedUrl = prefs.getString(_prefCustomIpKey);
        if (savedUrl != null && savedUrl.trim().isNotEmpty) {
          final normalizedSaved = _normalizeEc2Scheme(savedUrl.trim());
          if (!_allowsCustomUrl &&
              normalizedSaved != defaultLiveTunnelUrl &&
              !_isAllowedCloudTunnelUrl(normalizedSaved)) {
            await prefs.remove(_prefCustomIpKey);
            customIp = null;
            _activeBaseUrl = defaultLiveTunnelUrl;
            debugPrint(
                '[DocuLens API] Removed saved non-EC2 backend URL; native apps use EC2 or HTTPS tunnel.');
          } else {
            setCustomIp(normalizedSaved, persist: false);
          }
        }
      }
    } catch (_) {}

    await getGuestSessionId();

    try {
      final storedToken = await _secureStorage.read(key: _secureJwtKey);
      if (storedToken != null && storedToken.trim().isNotEmpty) {
        authToken = storedToken.trim();
      } else {
        authToken = null;
      }
    } catch (e) {
      debugPrint('[DocuLens API] secure JWT read failed: ${e.runtimeType}');
      authToken = null;
    }
  }

  static Future<void> _saveToken(String token) async {
    try {
      await _secureStorage.write(key: _secureJwtKey, value: token);
      authToken = token;
      debugPrint('[DocuLens API] secure JWT storage write succeeded');
    } catch (e) {
      authToken = null;
      debugPrint(
          '[DocuLens API] secure JWT storage write failed: ${e.runtimeType}');
      throw const ApiException(
          'Could not securely save your session. Please try again.');
    }
  }

  static Future<void> _deleteToken() async {
    authToken = null;
    currentUser = null;
    try {
      await _secureStorage.delete(key: _secureJwtKey);
    } catch (_) {}
  }

  /// Clears active user credentials, JWT secure storage, and decoded image cache.
  /// Preserves the device's isolated X-Guest-Session-ID cleanly.
  Future<void> clearInvalidSession() async {
    await _deleteToken();
    _clearImageCacheSafely();
  }

  /// Retrieves or generates a stable, client-specific Guest Session UUID.
  /// Persisted in SharedPreferences so this device's guest vault is isolated from other devices.
  static Future<String> getGuestSessionId() async {
    if (_guestSessionId != null && _guestSessionId!.isNotEmpty) {
      return _guestSessionId!;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      String? stored = prefs.getString(_prefGuestSessionKey);
      if (stored == null || stored.isEmpty) {
        final rand = Random.secure();
        final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
        stored =
            'guest_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
        await prefs.setString(_prefGuestSessionKey, stored);
      }
      _guestSessionId = stored;
      return stored;
    } catch (_) {
      if (_guestSessionId == null || _guestSessionId!.isEmpty) {
        final rand = Random.secure();
        final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
        _guestSessionId =
            'guest_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
      }
      return _guestSessionId!;
    }
  }

  /// Synchronous accessor for headers, using initialized or secure device session token.
  static String get syncGuestSessionId {
    if (_guestSessionId == null || _guestSessionId!.isEmpty) {
      final rand = Random.secure();
      final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
      _guestSessionId =
          'guest_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
    }
    return _guestSessionId!;
  }

  static Map<String, String> get authHeaders {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'X-Guest-Session-ID': syncGuestSessionId,
    };
    if (authToken != null && authToken!.isNotEmpty) {
      headers['Authorization'] = 'Bearer $authToken';
    }
    return headers;
  }

  static List<String> get candidateUrls {
    if (_isDemoBuild && !allowCustomUrlForTesting) {
      return [_initialBaseUrl];
    }
    if (!_allowsCustomUrl) {
      if (customIp != null &&
          customIp!.isNotEmpty &&
          _isAllowedCloudTunnelUrl(_activeBaseUrl)) {
        return [_activeBaseUrl, defaultLiveTunnelUrl];
      }
      return [defaultLiveTunnelUrl];
    }

    final list = <String>[];
    if (customIp != null && customIp!.isNotEmpty) {
      list.add(_activeBaseUrl);
    }
    if (kIsWeb) {
      for (final url in ['http://127.0.0.1:8000', 'http://localhost:8000']) {
        if (!list.contains(url)) list.add(url);
      }
    }
    if (!list.contains(defaultLiveTunnelUrl)) {
      list.add(defaultLiveTunnelUrl);
    }
    return list;
  }

  static String get baseUrl => _activeBaseUrl;

  static bool get _allowsCustomUrl => kIsWeb || allowCustomUrlForTesting;

  static bool _isAllowedCloudTunnelUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase();
    return host.endsWith('.trycloudflare.com') ||
        host.endsWith('.ngrok-free.app') ||
        host.endsWith('.ngrok.io') ||
        host.endsWith('.hf.space');
  }

  static String _normalizeEc2Scheme(String raw) {
    final clean = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (clean == 'https://98.94.207.213:8000') {
      return defaultLiveTunnelUrl;
    }
    return clean;
  }

  static String _safeEndpoint(Uri uri) {
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port${uri.path}';
  }

  static void _removeSavedCustomUrl() {
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefCustomIpKey);
      } catch (e) {
        debugPrint(
            '[DocuLens API] Could not clear saved backend URL: ${e.runtimeType}');
      }
    }());
  }

  static void setCustomIp(String ip, {bool persist = true}) {
    final trimmed = _normalizeEc2Scheme(ip);
    final isCloudTunnel = _isAllowedCloudTunnelUrl(trimmed);
    if (!_allowsCustomUrl && !isCloudTunnel) {
      customIp = null;
      _activeBaseUrl = _initialBaseUrl;
      if (trimmed.isNotEmpty &&
          trimmed.replaceAll(RegExp(r'/+$'), '') != _initialBaseUrl) {
        debugPrint(_isDemoBuild
            ? '[DocuLens API] Ignoring backend override; demo builds use their build-time endpoint.'
            : '[DocuLens API] Ignoring non-EC2 backend URL; native apps use EC2 only.');
      }
      if (persist) {
        _removeSavedCustomUrl();
      }
      return;
    }

    if (trimmed.isEmpty) {
      customIp = null;
      _activeBaseUrl = _initialBaseUrl;
      if (persist) {
        SharedPreferences.getInstance().then((prefs) {
          prefs.remove(_prefCustomIpKey);
        }).catchError((_) {});
      }
      return;
    }

    customIp = trimmed;
    String clean = trimmed.replaceAll(RegExp(r'/+$'), '');
    if (clean.startsWith('http://') || clean.startsWith('https://')) {
      _activeBaseUrl = clean;
    } else if (clean.contains('trycloudflare.com') ||
        clean.contains('ngrok') ||
        clean.contains('hf.space') ||
        clean.contains('.com') ||
        clean.contains('.app')) {
      _activeBaseUrl = 'https://$clean';
    } else {
      clean = 'http://$clean';
      final uri = Uri.tryParse(clean);
      if (uri != null && uri.hasPort) {
        _activeBaseUrl = clean;
      } else {
        _activeBaseUrl = '$clean:8000';
      }
    }
    _activeBaseUrl = _activeBaseUrl.replaceAll(RegExp(r'/+$'), '');

    if (persist) {
      SharedPreferences.getInstance().then((prefs) {
        prefs.setString(_prefCustomIpKey, _activeBaseUrl);
      }).catchError((_) {});
    }
  }

  static Future<bool> _probeHealthUrl(String url,
      {Duration timeout = const Duration(seconds: 3)}) async {
    final client = _client;
    try {
      final res = await client.get(Uri.parse('$url/health')).timeout(timeout);
      final body = res.body.trim();
      if (res.statusCode == 200 &&
          body.isNotEmpty &&
          !body.startsWith('<') &&
          !body.startsWith('<!DOCTYPE')) {
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map<String, dynamic> && decoded['status'] == 'ok') {
            return true;
          }
        } catch (_) {
          return false;
        }
      }
      return false;
    } finally {
      _closeClient(client);
    }
  }

  /// Probe candidate /health endpoints until ready or the retry budget expires.
  Future<String> findWorkingBaseUrl(
      {Duration timeout = const Duration(seconds: 3),
      List<Duration> retryDelays = _healthRetryDelays,
      Duration retryBudget = _healthRetryBudget}) async {
    Object? lastErr;
    bool timedOut = false;
    final stopwatch = Stopwatch()..start();

    for (var attempt = 0;; attempt++) {
      for (final url in candidateUrls) {
        final remaining = retryBudget - stopwatch.elapsed;
        if (remaining <= Duration.zero) break;

        final client = _client;
        var endpoint = 'configured backend /health';
        try {
          final healthUri = Uri.parse('$url/health');
          endpoint = _safeEndpoint(healthUri);
          debugPrint('[DocuLens API] GET $endpoint');
          final requestTimeout = timeout < remaining ? timeout : remaining;
          final res = await client.get(healthUri).timeout(requestTimeout);
          debugPrint('[DocuLens API] GET $endpoint -> HTTP ${res.statusCode}');
          final body = res.body.trim();
          if (res.statusCode == 200 &&
              body.isNotEmpty &&
              !body.startsWith('<') &&
              !body.startsWith('<!DOCTYPE')) {
            final decoded = jsonDecode(body);
            if (decoded is Map<String, dynamic> && decoded['status'] == 'ok') {
              _activeBaseUrl = url;
              lastConnectionOk = true;
              lastConnectionError = null;
              return url;
            }
          }
          lastErr = 'HTTP ${res.statusCode} from $url/health';
        } on TimeoutException catch (e) {
          debugPrint('[DocuLens API] GET $endpoint timed out');
          timedOut = true;
          lastErr = e;
        } catch (e) {
          debugPrint('[DocuLens API] GET $endpoint failed: ${e.runtimeType}');
          lastErr = e;
        } finally {
          _closeClient(client);
        }
      }

      if (attempt >= retryDelays.length || stopwatch.elapsed >= retryBudget) {
        break;
      }

      final remaining = retryBudget - stopwatch.elapsed;
      if (remaining <= Duration.zero) break;
      final delay = retryDelays[attempt];
      debugPrint(
          '[DocuLens API] Health check failed; retrying in ${delay.inSeconds}s');
      await Future.delayed(delay < remaining ? delay : remaining);
    }

    lastConnectionOk = false;
    final msg = timedOut
        ? 'Connection timed out while contacting backend server.'
        : 'Backend server is unreachable. ${cleanErrorMessage(lastErr ?? '', 'Check server URL and network.')}';
    lastConnectionError = msg;
    throw BackendConnectionException(msg, isTimeout: timedOut);
  }

  /// Check a single explicit URL without falling back to default servers.
  Future<bool> checkHealthForUrl(String url,
      {Duration timeout = const Duration(seconds: 3)}) async {
    try {
      final ok = await _probeHealthUrl(url.replaceAll(RegExp(r'/+$'), ''),
          timeout: timeout);
      lastConnectionOk = ok;
      lastConnectionError =
          ok ? null : 'Server health check did not return status=ok.';
      return ok;
    } catch (e) {
      lastConnectionOk = false;
      lastConnectionError = cleanErrorMessage(e, 'Backend server unreachable.');
      return false;
    }
  }

  /// Validates any persisted JWT token against GET /auth/me during app startup.
  /// - Valid user -> restores currentUser and returns SessionRestoreStatus.authenticated
  /// - 401/403 or invalid/anonymous response -> clears stored JWT and returns expiredOrInvalid
  /// - Network timeout/5xx -> preserves stored JWT and returns serverUnreachable
  Future<SessionRestoreResult> restoreSession() async {
    final token = authToken;
    if (token == null || token.isEmpty) {
      currentUser = null;
      return const SessionRestoreResult(SessionRestoreStatus.unauthenticated);
    }

    final client = _client;
    try {
      final workingBaseUrl = await findWorkingBaseUrl();
      final sessionUri = Uri.parse('$workingBaseUrl/auth/me');
      debugPrint(
          '[DocuLens API] GET ${_safeEndpoint(sessionUri)} (session restore)');
      final res = await client.get(
        sessionUri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 8));
      debugPrint(
          '[DocuLens API] GET ${_safeEndpoint(sessionUri)} -> HTTP ${res.statusCode}');

      if (res.statusCode == 200) {
        final body = _safeJsonDecode(res, 'Session check');
        if (body is Map<String, dynamic>) {
          final int? id = (body['id'] as num?)?.toInt();
          final String username = body['username']?.toString() ?? '';
          if (id != null &&
              id > 0 &&
              username.isNotEmpty &&
              username != 'anonymous_guest' &&
              !username.startsWith('guest_')) {
            currentUser = {
              'id': id,
              'username': username,
              'is_admin': body['is_admin'] == true,
            };
            lastConnectionOk = true;
            lastConnectionError = null;
            return const SessionRestoreResult(
                SessionRestoreStatus.authenticated);
          }
        }
        await clearInvalidSession();
        return const SessionRestoreResult(
          SessionRestoreStatus.expiredOrInvalid,
          'Saved session could not be verified. Please sign in again.',
        );
      }

      if (res.statusCode == 401 || res.statusCode == 403) {
        debugPrint(
            '[DocuLens API] stored session rejected: HTTP ${res.statusCode}');
        await clearInvalidSession();
        return const SessionRestoreResult(
          SessionRestoreStatus.expiredOrInvalid,
          'Your session has expired or was invalidated. Please sign in again.',
        );
      }

      lastConnectionOk = false;
      final err =
          'Server temporarily unavailable (HTTP ${res.statusCode}). Retry to verify session.';
      lastConnectionError = err;
      return SessionRestoreResult(SessionRestoreStatus.serverUnreachable, err);
    } on TimeoutException {
      debugPrint('[DocuLens API] session restore timed out');
      lastConnectionOk = false;
      const err =
          'Connection timed out while verifying your saved session. Please retry.';
      lastConnectionError = err;
      return const SessionRestoreResult(
          SessionRestoreStatus.serverUnreachable, err);
    } catch (e) {
      debugPrint('[DocuLens API] session restore failed: ${e.runtimeType}');
      lastConnectionOk = false;
      final err =
          'Backend server unreachable (${cleanErrorMessage(e)}). Your saved session is preserved—tap Retry.';
      lastConnectionError = err;
      return SessionRestoreResult(SessionRestoreStatus.serverUnreachable, err);
    } finally {
      _closeClient(client);
    }
  }

  /// Safe JSON response parser that prevents FormatException on HTML error pages.
  static dynamic _safeJsonDecode(http.Response res, String actionName) {
    final text = res.body.trim();
    if (text.isEmpty) {
      if (res.statusCode >= 400) {
        throw ApiException(
            'Service error (HTTP ${res.statusCode}). Please try again.',
            statusCode: res.statusCode);
      }
      return {};
    }
    if (text.startsWith('<') ||
        text.startsWith('<!DOCTYPE') ||
        (res.headers['content-type'] ?? '').contains('text/html')) {
      throw BackendConnectionException(
        'Received non-JSON HTML response from server (HTTP ${res.statusCode}).',
        statusCode: res.statusCode,
      );
    }
    try {
      return jsonDecode(text);
    } catch (_) {
      if (res.statusCode >= 400) {
        throw ApiException('$actionName failed (HTTP ${res.statusCode}).',
            statusCode: res.statusCode);
      }
      throw const BackendConnectionException(
          'Invalid JSON response received from backend server.');
    }
  }

  /// Sanitized error message formatter without leaking secrets, stack traces, or raw URLs.
  static String cleanErrorMessage(
    Object error, [
    String defaultMsg = 'Unable to complete request. Please try again.',
  ]) {
    if (error is ApiException) {
      return error.message;
    }
    final errStr = error.toString();
    if (errStr.contains('Incorrect username or password')) {
      return 'Incorrect username or password. Please verify credentials.';
    }
    if (errStr.contains('401') ||
        errStr.contains('Could not validate credentials')) {
      return 'Your session has expired. Please sign in again.';
    }
    if (errStr.contains('Username already registered') ||
        errStr.contains('already registered')) {
      return 'This username is already taken. Please choose another username.';
    }
    if (error is SocketException ||
        errStr.contains('SocketException') ||
        errStr.contains('Connection refused') ||
        errStr.contains('Failed host lookup') ||
        errStr.contains('ClientException')) {
      return 'Backend server is unreachable. Check your server URL and network.';
    }
    if (error is TimeoutException ||
        errStr.contains('TimeoutException') ||
        errStr.contains('Timed Out')) {
      return 'Connection timed out. Please check the server and try again.';
    }
    if (errStr.contains('FormatException') ||
        errStr.contains('Unexpected character') ||
        errStr.contains('HTML') ||
        errStr.contains('<!DOCTYPE')) {
      return 'Received an unexpected server response. Please verify the backend URL.';
    }
    if (errStr.contains('500') || errStr.contains('Internal Server Error')) {
      return 'Backend service encountered an internal error. Please try again.';
    }
    final cleaned = errStr.replaceAll('Exception: ', '').trim();
    if (cleaned.contains('http://') ||
        cleaned.contains('https://') ||
        cleaned.contains('Errno') ||
        cleaned.contains('Traceback')) {
      return defaultMsg;
    }
    return cleaned.isNotEmpty ? cleaned : defaultMsg;
  }

  String _formatErrorMessage(Object error, String defaultMsg) {
    return cleanErrorMessage(error, defaultMsg);
  }

  /// Sign In with username and password, storing JWT in FlutterSecureStorage.
  /// Never stores passwords and never exposes JWT in logs/UI.
  Future<Map<String, dynamic>> login(String username, String password) async {
    final client = _client;
    Uri? loginUri;
    try {
      final workingBaseUrl = await findWorkingBaseUrl();
      loginUri = Uri.parse('$workingBaseUrl/auth/login');
      debugPrint('[DocuLens API] POST ${_safeEndpoint(loginUri)}');
      final res = await client
          .post(
            loginUri,
            headers: {'Content-Type': 'application/json'},
            body:
                jsonEncode({'username': username.trim(), 'password': password}),
          )
          .timeout(const Duration(seconds: 15));
      debugPrint(
          '[DocuLens API] POST ${_safeEndpoint(loginUri)} -> HTTP ${res.statusCode}');

      final body = _safeJsonDecode(res, 'Login');
      if (res.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'Login failed (HTTP ${res.statusCode})';
        if (res.statusCode == 401) {
          debugPrint('[DocuLens API] login rejected: HTTP 401, detail=$detail');
        }
        throw ApiException(detail,
            statusCode: res.statusCode, isAuthError: res.statusCode == 401);
      }

      if (body is! Map<String, dynamic> ||
          body['access_token'] == null ||
          body['access_token'].toString().isEmpty) {
        throw const ApiException('Server did not return a valid access token.');
      }

      // Clear prior account image cache before switching active user
      _clearImageCacheSafely();

      await _saveToken(body['access_token'].toString());
      currentUser = {
        'id': (body['user_id'] as num?)?.toInt(),
        'username': body['username']?.toString() ?? username.trim(),
        'is_admin': body['is_admin'] == true,
      };
      lastConnectionOk = true;
      lastConnectionError = null;
      return currentUser!;
    } catch (e) {
      if (loginUri != null) {
        debugPrint(
            '[DocuLens API] POST ${_safeEndpoint(loginUri)} failed: ${e.runtimeType}');
      }
      if (e is ApiException) rethrow;
      throw BackendConnectionException(_formatErrorMessage(e, 'Login failed'));
    } finally {
      _closeClient(client);
    }
  }

  /// Register a standard tenant user account.
  /// Client-side admin registration paths are disabled per Phase 1 / Phase 2B.1 security policy.
  Future<Map<String, dynamic>> register(
    String username,
    String password, {
    bool isAdmin =
        false, // Kept unused solely for source compatibility with legacy calls
  }) async {
    final client = _client;
    try {
      await findWorkingBaseUrl();
      final res = await client
          .post(
            Uri.parse('$_activeBaseUrl/auth/register'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'username': username.trim(),
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final body = _safeJsonDecode(res, 'Registration');
      if (res.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'Registration failed (HTTP ${res.statusCode})';
        throw ApiException(detail, statusCode: res.statusCode);
      }
      lastConnectionOk = true;
      lastConnectionError = null;
      return body as Map<String, dynamic>;
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(e, 'Registration failed'));
    } finally {
      _closeClient(client);
    }
  }

  /// Logout current active user, remove stored JWT, purge caches, and keep isolated guest UUID.
  Future<void> logout() async {
    await clearInvalidSession();
  }

  /// Fetch list of registered users (Admin only on Phase 1.5 backend).
  Future<List<Map<String, dynamic>>> fetchAvailableUsers() async {
    final client = _client;
    try {
      final res = await client
          .get(
            Uri.parse('$_activeBaseUrl/auth/users'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List<dynamic>;
        return list.cast<Map<String, dynamic>>();
      }
      return [];
    } catch (e) {
      if (e is AuthExpiredException) rethrow;
      return [];
    } finally {
      _closeClient(client);
    }
  }

  /// Retrieve documents scoped strictly to current authenticated user or isolated guest session.
  /// Throws AuthExpiredException on 401 and BackendConnectionException / ApiException on failures.
  Future<List<Map<String, dynamic>>> fetchTenantDocuments() async {
    final client = _client;
    try {
      final res = await client
          .get(
            Uri.parse('$_activeBaseUrl/images'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 45));

      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (res.statusCode >= 400) {
        final body = _safeJsonDecode(res, 'Load documents');
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'Failed to load documents (HTTP ${res.statusCode}).';
        throw ApiException(detail, statusCode: res.statusCode);
      }

      final decoded = _safeJsonDecode(res, 'Load documents');
      if (decoded is! List) {
        throw const BackendConnectionException(
            'Unexpected response while loading documents.');
      }
      lastConnectionOk = true;
      lastConnectionError = null;
      return decoded.cast<Map<String, dynamic>>();
    } on TimeoutException catch (e) {
      lastConnectionOk = false;
      final msg = cleanErrorMessage(e);
      lastConnectionError = msg;
      throw BackendConnectionException(msg, isTimeout: true);
    } catch (e) {
      if (e is ApiException) rethrow;
      lastConnectionOk = false;
      final msg =
          _formatErrorMessage(e, 'Unable to load documents from server.');
      lastConnectionError = msg;
      throw BackendConnectionException(msg);
    } finally {
      _closeClient(client);
    }
  }

  Future<Map<String, dynamic>> fetchImageMetadata(int imageId) async {
    final client = _client;
    try {
      final response = await client
          .get(
            Uri.parse('$_activeBaseUrl/images/$imageId'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      final body = _safeJsonDecode(response, 'Refresh document');
      if (response.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'Could not refresh document (HTTP ${response.statusCode}).';
        throw ApiException(detail, statusCode: response.statusCode);
      }
      if (body is! Map<String, dynamic>) {
        throw const ApiException('Unexpected document metadata response.');
      }
      return body;
    } on TimeoutException catch (error) {
      throw BackendConnectionException(
        _formatErrorMessage(error, 'Document status refresh timed out'),
        isTimeout: true,
      );
    } catch (error) {
      if (error is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(error, 'Could not refresh document status'));
    } finally {
      _closeClient(client);
    }
  }

  /// Incremental synchronization check against backend.
  Future<Map<String, dynamic>> checkImagesForSync(
      List<Map<String, dynamic>> files) async {
    final client = _client;
    try {
      final res = await client
          .post(
            Uri.parse('$_activeBaseUrl/images/sync-check'),
            headers: authHeaders,
            body: jsonEncode({'files': files}),
          )
          .timeout(const Duration(seconds: 45));

      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (res.statusCode == 200) {
        return jsonDecode(res.body) as Map<String, dynamic>;
      }
      throw ApiException('Sync check failed (HTTP ${res.statusCode}).',
          statusCode: res.statusCode);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(e, 'Sync check failed.'));
    } finally {
      _closeClient(client);
    }
  }

  Future<Map<String, dynamic>> uploadImageBytes(
    List<int> bytes,
    String filename, {
    bool asyncProcessing = false,
  }) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      final client = _client;
      try {
        final uri = Uri.parse(
            '$_activeBaseUrl/upload${asyncProcessing ? '?async_processing=true' : ''}');
        final request = http.MultipartRequest('POST', uri);
        request.headers['X-Guest-Session-ID'] = syncGuestSessionId;
        if (authToken != null && authToken!.isNotEmpty) {
          request.headers['Authorization'] = 'Bearer $authToken';
        }
        request.files.add(
          http.MultipartFile.fromBytes(
            'file',
            bytes,
            filename: filename,
          ),
        );

        final streamed =
            await client.send(request).timeout(const Duration(seconds: 210));
        final response = await http.Response.fromStream(streamed);
        final body = _safeJsonDecode(response, 'Upload');

        if (response.statusCode == 401) {
          await clearInvalidSession();
          throw const AuthExpiredException();
        }
        if (response.statusCode >= 400) {
          throw ApiException(
            body is Map && body.containsKey('detail')
                ? body['detail'].toString()
                : 'Upload failed (HTTP ${response.statusCode})',
            statusCode: response.statusCode,
          );
        }

        lastConnectionOk = true;
        lastConnectionError = null;
        return body as Map<String, dynamic>;
      } catch (e) {
        if (e is AuthExpiredException ||
            (e is ApiException && !e.isConnectionError)) {
          rethrow;
        }
        if (attempt == 0) {
          try {
            await findWorkingBaseUrl();
            continue;
          } catch (_) {
            // Fall through and throw original connection failure
          }
        }
        throw BackendConnectionException(
            _formatErrorMessage(e, 'Upload failed'));
      } finally {
        _closeClient(client);
      }
    }
    throw const BackendConnectionException(
        'Upload failed after connection retry.');
  }

  /// Retrieve real-time background sync queue metrics and worker status.
  Future<Map<String, dynamic>> getSyncStatus() async {
    final client = _client;
    try {
      final res = await client
          .get(
            Uri.parse('$_activeBaseUrl/sync/status'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 30));

      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (res.statusCode == 200) {
        final body = _safeJsonDecode(res, 'Sync status');
        return body is Map<String, dynamic> ? body : {};
      }
      throw ApiException('Sync status error (HTTP ${res.statusCode}).',
          statusCode: res.statusCode);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(e, 'Unable to read sync status.'));
    } finally {
      _closeClient(client);
    }
  }

  /// Execute multimodal backend search without hiding network errors, HTTP errors, or 401s as empty results.
  Future<SearchResponse> search(String query) async {
    return _postSearchEndpoint('/search', query, label: 'Search');
  }

  /// Execute CLIP visual region search via /search/visual_region without masking failures.
  Future<SearchResponse> searchVisualRegions(String query) async {
    return _postSearchEndpoint('/search/visual_region', query,
        label: 'Visual Search');
  }

  /// Search decoded QR payloads directly rather than filtering generic results.
  Future<SearchResponse> searchQrPayloads(String query) async {
    try {
      return await _postSearchEndpoint('/search/qr', query, label: 'QR Search');
    } on ApiException catch (error) {
      if (error.statusCode != 404) rethrow;
      debugPrint(
          '[DocuLens API] QR-only endpoint unavailable; using general search compatibility path');
      return search(query);
    }
  }

  Future<SearchResponse> searchPerson(String query) {
    return _postSearchEndpoint('/search/person', query, label: 'Person search');
  }

  Future<SearchResponse> searchGeo(String city) {
    return _postJsonSearchEndpoint(
      '/search/geo',
      {'city': city},
      label: 'Location search',
    );
  }

  Future<SearchResponse> searchCrowd({int minPeople = 2}) {
    return _postJsonSearchEndpoint(
      '/search/crowd',
      {'min_people': minPeople},
      label: 'Crowd search',
    );
  }

  Future<SearchResponse> searchFaceByBytes(
    Uint8List bytes,
    String fileName,
  ) async {
    final client = _client;
    try {
      final uri = Uri.parse('$_activeBaseUrl/search/face');
      final req = http.MultipartRequest('POST', uri);
      req.headers['X-Guest-Session-ID'] = syncGuestSessionId;
      if (authToken != null && authToken!.isNotEmpty) {
        req.headers['Authorization'] = 'Bearer $authToken';
      }
      req.files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: fileName),
      );
      final streamed = await client.send(req).timeout(const Duration(seconds: 60));
      final response = await http.Response.fromStream(streamed);
      if (response.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      final body = _safeJsonDecode(response, 'Face search');
      if (response.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'Face search failed (HTTP ${response.statusCode}).';
        throw ApiException(detail, statusCode: response.statusCode);
      }
      if (body is! Map<String, dynamic>) {
        throw const BackendConnectionException(
            'Unexpected face search response format from server.');
      }
      lastConnectionOk = true;
      lastConnectionError = null;
      return SearchResponse.fromJson(body, _activeBaseUrl);
    } on TimeoutException catch (e) {
      lastConnectionOk = false;
      final msg = cleanErrorMessage(e);
      lastConnectionError = msg;
      throw BackendConnectionException(msg, isTimeout: true);
    } catch (e) {
      if (e is ApiException) rethrow;
      lastConnectionOk = false;
      final msg = _formatErrorMessage(e, 'Face search could not connect to server.');
      lastConnectionError = msg;
      throw BackendConnectionException(msg);
    } finally {
      _closeClient(client);
    }
  }

  Future<SearchResponse> _postSearchEndpoint(
    String path,
    String query, {
    required String label,
  }) {
    return _postJsonSearchEndpoint(path, {'query': query}, label: label);
  }

  Future<SearchResponse> _postJsonSearchEndpoint(
    String path,
    Map<String, dynamic> payload, {
    required String label,
  }) async {
    final client = _client;
    try {
      final response = await client
          .post(
            Uri.parse('$_activeBaseUrl$path'),
            headers: authHeaders,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 60));

      if (response.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }

      final body = _safeJsonDecode(response, label);
      if (response.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : '$label failed (HTTP ${response.statusCode}).';
        throw ApiException(detail, statusCode: response.statusCode);
      }

      if (body is! Map<String, dynamic>) {
        throw const BackendConnectionException(
            'Unexpected search response format from server.');
      }

      lastConnectionOk = true;
      lastConnectionError = null;
      return SearchResponse.fromJson(body, _activeBaseUrl);
    } on TimeoutException catch (e) {
      lastConnectionOk = false;
      final msg = cleanErrorMessage(e);
      lastConnectionError = msg;
      throw BackendConnectionException(msg, isTimeout: true);
    } catch (e) {
      if (e is ApiException) rethrow;
      lastConnectionOk = false;
      final msg = _formatErrorMessage(e, '$label could not connect to server.');
      lastConnectionError = msg;
      throw BackendConnectionException(msg);
    } finally {
      _closeClient(client);
    }
  }

  Future<RelationshipResponse> getRelationships(int imageId) async {
    final client = _client;
    try {
      final response = await client
          .get(
            Uri.parse('$_activeBaseUrl/images/$imageId/relationships'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      final body = _safeJsonDecode(response, 'Fetch relationships');
      if (response.statusCode >= 400) {
        throw ApiException(
          body is Map && body.containsKey('detail')
              ? body['detail'].toString()
              : 'Failed to fetch relationships',
          statusCode: response.statusCode,
        );
      }

      return RelationshipResponse.fromJson(
          body as Map<String, dynamic>, _activeBaseUrl);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(e, 'Failed to fetch relationships'));
    } finally {
      _closeClient(client);
    }
  }

  String getExportPdfUrl(int imageId) {
    return '$_activeBaseUrl/images/$imageId/export-pdf';
  }

  /// Downloads searchable PDF bytes for a single document with strict auth & error checks.
  Future<List<int>> exportSinglePdf(int imageId) async {
    final client = _client;
    try {
      final response = await client
          .get(
            Uri.parse('$_activeBaseUrl/images/$imageId/export-pdf'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 60));

      if (response.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (response.statusCode >= 400) {
        final body = _safeJsonDecode(response, 'Export PDF');
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'PDF export failed (HTTP ${response.statusCode}).';
        throw ApiException(detail, statusCode: response.statusCode);
      }
      return response.bodyBytes;
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(e, 'PDF export failed'));
    } finally {
      _closeClient(client);
    }
  }

  Future<List<int>> exportMultiPdf(List<int> imageIds) async {
    final client = _client;
    try {
      final response = await client
          .post(
            Uri.parse('$_activeBaseUrl/images/export-multi-pdf'),
            headers: authHeaders,
            body: jsonEncode({'image_ids': imageIds}),
          )
          .timeout(const Duration(seconds: 90));

      if (response.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (response.statusCode >= 400) {
        final body = _safeJsonDecode(response, 'Multi-page PDF export');
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : 'Multi-page PDF compilation failed (HTTP ${response.statusCode}).';
        throw ApiException(detail, statusCode: response.statusCode);
      }
      return response.bodyBytes;
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(
          _formatErrorMessage(e, 'Multi-page PDF compilation failed'));
    } finally {
      _closeClient(client);
    }
  }

  /// Safely deletes a document and purges local in-memory image cache
  Future<bool> deleteDocument(int imageId) async {
    final client = _client;
    try {
      final res = await client
          .delete(
            Uri.parse('$_activeBaseUrl/images/$imageId'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      if (res.statusCode == 200) {
        _clearImageCacheSafely();
        return true;
      }
      final body = _safeJsonDecode(res, 'Delete document');
      final detail = body is Map && body.containsKey('detail')
          ? body['detail'].toString()
          : 'Delete failed (HTTP ${res.statusCode}).';
      throw ApiException(detail, statusCode: res.statusCode);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(_formatErrorMessage(e, 'Delete failed'));
    } finally {
      _closeClient(client);
    }
  }

  Future<Map<String, dynamic>> _getJsonEndpoint(
    String path,
    String actionName,
  ) async {
    final base = await findWorkingBaseUrl();
    final client = _client;
    try {
      final res = await client
          .get(
            Uri.parse('$base$path'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      final body = _safeJsonDecode(res, actionName);
      if (res.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : '$actionName failed (HTTP ${res.statusCode}).';
        throw ApiException(detail, statusCode: res.statusCode);
      }
      if (body is Map<String, dynamic>) {
        return body;
      }
      if (body is Map) {
        return Map<String, dynamic>.from(body);
      }
      throw ApiException('Unexpected response format for $actionName.');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(_formatErrorMessage(e, actionName));
    } finally {
      _closeClient(client);
    }
  }

  /// Parses structured receipt/invoice fields (items, taxes, total) for a document.
  Future<Map<String, dynamic>> parseInvoice(int imageId) {
    return _getJsonEndpoint('/parse-invoice/$imageId', 'Receipt analysis');
  }

  /// Generates an extractive executive summary and tone analysis for a document.
  Future<Map<String, dynamic>> getDocumentSummary(int imageId) {
    return _getJsonEndpoint('/documents/$imageId/summary', 'Document summary');
  }

  /// Verifies any Ed25519/LSB steganography signature embedded in the document image.
  Future<Map<String, dynamic>> verifyStegoSignature(int imageId) {
    return _getJsonEndpoint(
      '/patentable/stego-verify/$imageId',
      'Steganography verification',
    );
  }

  Future<Map<String, dynamic>> _postJsonEndpoint(
    String path,
    Map<String, dynamic> payload,
    String actionName,
  ) async {
    final base = await findWorkingBaseUrl();
    final client = _client;
    try {
      final res = await client
          .post(
            Uri.parse('$base$path'),
            headers: authHeaders,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 25));
      if (res.statusCode == 401) {
        await clearInvalidSession();
        throw const AuthExpiredException();
      }
      final body = _safeJsonDecode(res, actionName);
      if (res.statusCode >= 400) {
        final detail = body is Map && body.containsKey('detail')
            ? body['detail'].toString()
            : '$actionName failed (HTTP ${res.statusCode}).';
        throw ApiException(detail, statusCode: res.statusCode);
      }
      if (body is Map<String, dynamic>) {
        return body;
      }
      if (body is Map) {
        return Map<String, dynamic>.from(body);
      }
      throw ApiException('Unexpected response format for $actionName.');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw BackendConnectionException(_formatErrorMessage(e, actionName));
    } finally {
      _closeClient(client);
    }
  }

  /// Searches using a full natural-language instruction (including exclusions).
  Future<Map<String, dynamic>> searchByInstruction(
    String instruction, {
    int maxResults = 10,
  }) {
    return _postJsonEndpoint(
      '/search/instruction',
      {'instruction': instruction, 'max_results': maxResults},
      'Instruction search',
    );
  }

  /// Compares document versions or before-and-after changes across the vault.
  Future<Map<String, dynamic>> searchChangeAware(String query) {
    return _postJsonEndpoint(
      '/search/change-aware',
      {'query': query},
      'Change-aware comparison',
    );
  }

  /// Answers study questions over educational document text.
  Future<Map<String, dynamic>> educationalSemanticSearch(
    String question, {
    int? documentId,
    String? text,
  }) {
    return _postJsonEndpoint(
      '/educational/semantic-search',
      {
        'question': question,
        if (documentId != null) 'document_id': documentId,
        if (text != null && text.isNotEmpty) 'text': text,
      },
      'Educational Q&A search',
    );
  }

  /// Runs Search Desk summary + query-related highlighting analysis.
  Future<Map<String, dynamic>> searchDeskAnalysis({
    int? documentId,
    String? text,
    String? searchQuery,
  }) {
    return _postJsonEndpoint(
      '/documents/search-desk-analysis',
      {
        if (documentId != null) 'document_id': documentId,
        if (text != null && text.isNotEmpty) 'text': text,
        if (searchQuery != null && searchQuery.isNotEmpty)
          'search_query': searchQuery,
      },
      'Search Desk analysis',
    );
  }

  /// Runs the rule-based expert helper to suggest actions for a document.
  Future<Map<String, dynamic>> expertDiagnose({
    int? documentId,
    String? text,
    String? problemQuery,
  }) {
    return _postJsonEndpoint(
      '/expert/diagnose',
      {
        if (documentId != null) 'document_id': documentId,
        if (text != null && text.isNotEmpty) 'text': text,
        if (problemQuery != null && problemQuery.isNotEmpty)
          'problem_query': problemQuery,
      },
      'Rule-based document helper',
    );
  }
}
