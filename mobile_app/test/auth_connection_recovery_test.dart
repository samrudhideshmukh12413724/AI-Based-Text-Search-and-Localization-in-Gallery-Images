import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/main.dart';
import 'package:ai_image_search/screens/auth_screen.dart';
import 'package:ai_image_search/screens/dashboard_tab.dart';
import 'package:ai_image_search/screens/main_shell.dart';
import 'package:ai_image_search/screens/search_tab.dart';
import 'package:ai_image_search/screens/settings_tab.dart';
import 'package:ai_image_search/screens/vault_tab.dart';
import 'package:ai_image_search/services/api_service.dart';
import 'package:ai_image_search/widgets/connection_error_view.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await ApiService.resetStateForTesting();
    ApiService.allowCustomUrlForTesting = true;
    ApiService.testHttpClient = null;
  });

  tearDown(() async {
    ApiService.testHttpClient = null;
    await ApiService.resetStateForTesting();
  });

  test('Native app ignores non-EC2 URL overrides', () async {
    ApiService.allowCustomUrlForTesting = false;
    SharedPreferences.setMockInitialValues({
      'doculens_custom_ip': 'http://127.0.0.1:8000',
    });

    await ApiService.init();

    expect(ApiService.baseUrl, ApiService.defaultLiveTunnelUrl);
    expect(ApiService.candidateUrls, [ApiService.defaultLiveTunnelUrl]);
    expect(
        (await SharedPreferences.getInstance())
            .containsKey('doculens_custom_ip'),
        isFalse);

    ApiService.setCustomIp('http://192.168.1.25:8000', persist: false);
    expect(ApiService.baseUrl, ApiService.defaultLiveTunnelUrl);
    expect(ApiService.candidateUrls, [ApiService.defaultLiveTunnelUrl]);
  });

  group('Phase 2B.1 — Secure JWT Persistence & /auth/me Validation', () {
    test('Login saves JWT in FlutterSecureStorage and never stores password',
        () async {
      final secureData = <String, String>{};
      FlutterSecureStorage.setMockInitialValues(secureData);

      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/health') {
          expect(req.url.host, '98.94.207.213');
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        expect(req.method, 'POST');
        expect(req.url.host, '98.94.207.213');
        expect(req.url.path, '/auth/login');
        expect(jsonDecode(req.body), {
          'username': 'alice_tester',
          'password': 'SuperSecret99!',
        });
        return http.Response(
          jsonEncode({
            'access_token': 'jwt.user.alice',
            'token_type': 'bearer',
            'user_id': 42,
            'username': 'alice_tester',
            'is_admin': false,
          }),
          200,
        );
      });

      final api = ApiService();
      await api.login('alice_tester', 'SuperSecret99!');

      expect(ApiService.isLoggedIn, isTrue);
      expect(ApiService.currentUserId, 42);
      expect(ApiService.currentUsername, 'alice_tester');

      const storage = FlutterSecureStorage();
      final allStored = await storage.readAll();
      expect(allStored['doculens_auth_jwt'], 'jwt.user.alice');
      expect(
          allStored.values.any((v) => v.contains('SuperSecret99!')), isFalse);
    });

    test('Login retries health discovery when the backend is still starting',
        () async {
      final requests = <String>[];
      var healthAttempts = 0;
      ApiService.testHttpClient = MockClient((req) async {
        requests.add('${req.method} ${req.url.path}');
        if (req.url.path == '/health') {
          healthAttempts++;
          if (healthAttempts == 1) {
            return http.Response(jsonEncode({'status': 'starting'}), 503);
          }
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }

        expect(req.method, 'POST');
        expect(req.url.path, '/auth/login');
        return http.Response(
          jsonEncode({
            'access_token': 'startup.retry.jwt',
            'user_id': 17,
            'username': 'startup_user',
            'is_admin': false,
          }),
          200,
        );
      });

      final result = await ApiService().login('startup_user', 'test-password');

      expect(result['username'], 'startup_user');
      expect(requests, [
        'GET /health',
        'GET /health',
        'POST /auth/login',
      ]);
    });

    test('Login falls back to the cloud when a saved custom URL is unreachable',
        () async {
      ApiService.setCustomIp('http://192.0.2.1:8000', persist: false);
      final requests = <http.Request>[];
      ApiService.testHttpClient = MockClient((req) async {
        requests.add(req);
        if (req.url.host == '192.0.2.1') {
          throw const SocketException('Connection refused');
        }
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        return http.Response(
          jsonEncode({
            'access_token': 'test.account.jwt',
            'token_type': 'bearer',
            'user_id': 9,
            'username': 'test_account',
            'is_admin': false,
          }),
          200,
        );
      });

      final result = await ApiService().login('test_account', 'test-password');

      expect(result['username'], 'test_account');
      expect(ApiService.baseUrl, ApiService.defaultLiveTunnelUrl);
      expect(requests.map((req) => '${req.method} ${req.url}'), [
        'GET http://192.0.2.1:8000/health',
        'GET ${ApiService.defaultLiveTunnelUrl}/health',
        'POST ${ApiService.defaultLiveTunnelUrl}/auth/login',
      ]);
      expect(jsonDecode(requests.last.body), {
        'username': 'test_account',
        'password': 'test-password',
      });

      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys()) {
        expect(prefs.get(k)?.toString().contains('SuperSecret99!') ?? false,
            isFalse);
      }
    });

    test(
        'Restart restores JWT from secure storage and validates via GET /auth/me',
        () async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'persisted.jwt.token'});
      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        expect(req.url.path, '/auth/me');
        expect(req.headers['Authorization'], 'Bearer persisted.jwt.token');
        return http.Response(
          jsonEncode(
              {'id': 77, 'username': 'restarted_user', 'is_admin': false}),
          200,
        );
      });

      await ApiService.init();
      expect(ApiService.isLoggedIn, isTrue);

      final result = await ApiService().restoreSession();
      expect(result.status, SessionRestoreStatus.authenticated);
      expect(ApiService.currentUserId, 77);
      expect(ApiService.currentUsername, 'restarted_user');
    });

    test('Session restore falls back from an invalid saved URL before /auth/me',
        () async {
      SharedPreferences.setMockInitialValues({
        'doculens_custom_ip': 'http://98.94 207.213:8000',
      });
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'persisted.jwt.token'});
      await ApiService.init();
      final requests = <http.Request>[];
      ApiService.testHttpClient = MockClient((req) async {
        requests.add(req);
        if (req.url.path == '/health' && req.url.toString().contains('%20')) {
          throw const FormatException('Invalid whitespace in saved host');
        }
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        expect(req.url.host, '98.94.207.213');
        expect(req.url.path, '/auth/me');
        return http.Response(
          jsonEncode({'id': 77, 'username': 'restarted_user'}),
          200,
        );
      });

      final result = await ApiService().restoreSession();

      expect(result.status, SessionRestoreStatus.authenticated);
      expect(ApiService.currentUsername, 'restarted_user');
      expect(requests.map((req) => '${req.method} ${req.url}'), [
        'GET http://98.94%20207.213:8000/health',
        'GET ${ApiService.defaultLiveTunnelUrl}/health',
        'GET ${ApiService.defaultLiveTunnelUrl}/auth/me',
      ]);
    });

    test(
        'Expired/invalid JWT (HTTP 401 on /auth/me) clears token and returns expiredOrInvalid',
        () async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'expired.jwt.token'});
      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        expect(req.url.path, '/auth/me');
        return http.Response(
            jsonEncode({'detail': 'Could not validate credentials'}), 401);
      });

      await ApiService.init();
      final result = await ApiService().restoreSession();
      expect(result.status, SessionRestoreStatus.expiredOrInvalid);
      expect(ApiService.isLoggedIn, isFalse);
      expect(ApiService.currentUserId, -1);

      final stored =
          await const FlutterSecureStorage().read(key: 'doculens_auth_jwt');
      expect(stored, isNull);
    });

    test('Server temporarily unreachable during /auth/me preserves saved JWT',
        () async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'valid.offline.token'});
      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        throw const SocketException('Connection refused');
      });

      await ApiService.init();
      final result = await ApiService().restoreSession();
      expect(result.status, SessionRestoreStatus.serverUnreachable);
      expect(ApiService.authToken, 'valid.offline.token');

      final stored =
          await const FlutterSecureStorage().read(key: 'doculens_auth_jwt');
      expect(stored, 'valid.offline.token');
    });

    test(
        'Register never sends is_admin: true even if legacy caller passes flag',
        () async {
      Map<String, dynamic>? sentBody;
      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        sentBody = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'message': 'User registered successfully',
            'user_id': 90,
            'username': 'newuser',
            'is_admin': false
          }),
          200,
        );
      });

      await ApiService().register('newuser', 'Password123', isAdmin: true);
      expect(sentBody?['username'], 'newuser');
      expect(sentBody?.containsKey('is_admin'), isFalse);
    });

    test(
        'Unauthenticated currentUserId is -1 (not 1) and guest session persists across logout',
        () async {
      await ApiService.init();
      final initialGuestId = ApiService.syncGuestSessionId;
      expect(initialGuestId, startsWith('guest_'));
      expect(ApiService.isLoggedIn, isFalse);
      expect(ApiService.currentUserId, -1);
      expect(ApiService.vaultDisplayLabel, 'Isolated Guest Vault');

      ApiService.authToken = 'tmp.jwt';
      ApiService.currentUser = {'id': 12, 'username': 'u12', 'is_admin': false};
      expect(ApiService.currentUserId, 12);

      await ApiService().logout();
      expect(ApiService.isLoggedIn, isFalse);
      expect(ApiService.currentUserId, -1);
      expect(ApiService.syncGuestSessionId, initialGuestId);
    });
  });

  group('Phase 2B.1 — Real Connection Check & API Error Handling', () {
    test(
        'findWorkingBaseUrl throws BackendConnectionException when server is unreachable or HTML',
        () async {
      ApiService.setCustomIp('http://127.0.0.1:9999', persist: false);
      ApiService.testHttpClient = MockClient((req) async {
        throw const SocketException('Connection refused');
      });

      await expectLater(
        () => ApiService().findWorkingBaseUrl(retryDelays: const []),
        throwsA(isA<BackendConnectionException>()),
      );
      expect(ApiService.lastConnectionOk, isFalse);

      ApiService.testHttpClient = MockClient((req) async {
        return http.Response('<html><body>502 Bad Gateway</body></html>', 502,
            headers: {'content-type': 'text/html'});
      });

      await expectLater(
        () => ApiService().findWorkingBaseUrl(retryDelays: const []),
        throwsA(isA<BackendConnectionException>()),
      );
      expect(ApiService.lastConnectionOk, isFalse);
    });

    test(
        'search() throws AuthExpiredException on 401 and clears invalid JWT instead of returning empty results',
        () async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'stale.jwt'});
      await ApiService.init();
      expect(ApiService.isLoggedIn, isTrue);

      ApiService.testHttpClient = MockClient((req) async {
        expect(req.url.path, '/search');
        return http.Response(
            jsonEncode({'detail': 'Could not validate credentials'}), 401);
      });

      await expectLater(
        () => ApiService().search('invoice'),
        throwsA(isA<AuthExpiredException>()),
      );
      expect(ApiService.isLoggedIn, isFalse);
      expect(await const FlutterSecureStorage().read(key: 'doculens_auth_jwt'),
          isNull);
    });

    test(
        'fetchTenantDocuments() throws BackendConnectionException offline and AuthExpiredException on 401',
        () async {
      ApiService.testHttpClient = MockClient((req) async {
        throw TimeoutException('Timed out');
      });

      await expectLater(
        () => ApiService().fetchTenantDocuments(),
        throwsA(isA<BackendConnectionException>()),
      );

      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'bad.jwt'});
      await ApiService.init();
      ApiService.testHttpClient = MockClient((req) async {
        return http.Response(jsonEncode({'detail': 'Unauthorized'}), 401);
      });

      await expectLater(
        () => ApiService().fetchTenantDocuments(),
        throwsA(isA<AuthExpiredException>()),
      );
      expect(ApiService.isLoggedIn, isFalse);
    });
  });

  group('Phase 2B.1 — Widget Flow Verification', () {
    testWidgets(
        'Startup opens MainShell automatically when saved JWT passes /auth/me',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'valid.startup.jwt'});
      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/auth/me') {
          return http.Response(
              jsonEncode(
                  {'id': 5, 'username': 'saved_alice', 'is_admin': false}),
              200);
        }
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        if (req.url.path == '/images') {
          return http.Response(jsonEncode([]), 200);
        }
        return http.Response('{}', 200);
      });

      await ApiService.init();
      await tester.pumpWidget(const AiImageSearchApp());
      await tester.pumpAndSettle();

      expect(find.byType(MainShell), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
    });

    testWidgets(
        'Startup shows ConnectionErrorView with preserved JWT when server unreachable',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'preserved.jwt'});
      ApiService.testHttpClient = MockClient((req) async {
        throw const SocketException('Network down');
      });

      await ApiService.init();
      await tester.pumpWidget(const AiImageSearchApp());
      await tester.pumpAndSettle();

      expect(find.byType(ConnectionErrorView), findsOneWidget);
      expect(find.text('Sign Out & Return to Login'), findsOneWidget);
      expect(await const FlutterSecureStorage().read(key: 'doculens_auth_jwt'),
          'preserved.jwt');
    });

    testWidgets(
        'DashboardTab reports Offline when backend is down instead of green Connected',
        (tester) async {
      ApiService.testHttpClient = MockClient((req) async {
        throw const SocketException('Connection refused');
      });

      await tester.pumpWidget(
        MaterialApp(
          home: DashboardTab(
            onSearchRequested: (_) {},
            onViewAllDocuments: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Offline'), findsOneWidget);
      expect(find.text('Connected'), findsNothing);
      expect(find.text('Retry Connection'), findsOneWidget);
    });

    testWidgets(
        'DashboardTab Sign Out clears JWT and navigates consistently to AuthScreen',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'alice.jwt'});
      await ApiService.init();
      ApiService.currentUser = {
        'id': 11,
        'username': 'alice',
        'is_admin': false
      };

      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/health')
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        if (req.url.path == '/images')
          return http.Response(jsonEncode([]), 200);
        return http.Response('{}', 200);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: DashboardTab(
            onSearchRequested: (_) {},
            onViewAllDocuments: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open profile sheet and tap Sign Out
      await tester.tap(find.byIcon(Icons.person_outline_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();

      expect(find.byType(AuthScreen), findsOneWidget);
      expect(ApiService.isLoggedIn, isFalse);
      expect(await const FlutterSecureStorage().read(key: 'doculens_auth_jwt'),
          isNull);
    });

    testWidgets(
        'SearchTab on HTTP 401 clears JWT and redirects to AuthScreen with expiration notice',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'doculens_auth_jwt': 'expired.search.jwt'});
      await ApiService.init();
      ApiService.currentUser = {
        'id': 11,
        'username': 'alice',
        'is_admin': false
      };

      ApiService.testHttpClient = MockClient((req) async {
        if (req.url.path == '/search') {
          return http.Response(
              jsonEncode({'detail': 'Could not validate credentials'}), 401);
        }
        return http.Response(jsonEncode({'status': 'ok'}), 200);
      });

      await tester
          .pumpWidget(const MaterialApp(home: SearchTab(initialQuery: 'tax')));
      await tester.pumpAndSettle();

      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.textContaining('expired'), findsOneWidget);
      expect(ApiService.isLoggedIn, isFalse);
      expect(find.text('No matching documents found in vault.'), findsNothing);
    });

    testWidgets('SettingsTab reports failure instead of fake Connected success',
        (tester) async {
      ApiService.setCustomIp('http://127.0.0.1:9999', persist: false);
      ApiService.testHttpClient = MockClient((req) async {
        throw const SocketException('Connection refused');
      });

      await tester.pumpWidget(const MaterialApp(home: SettingsTab()));
      await tester.pumpAndSettle();

      expect(find.text('Offline'), findsOneWidget);
      await tester.tap(find.text('Test Connection & Save'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Connection failed:'), findsOneWidget);
      expect(find.textContaining('Connected successfully'), findsNothing);
    });

    testWidgets(
        'SearchTab on offline or 401 does NOT show empty "No matching documents" or Continue Offline button',
        (tester) async {
      ApiService.testHttpClient = MockClient((req) async {
        throw const SocketException('Connection refused');
      });

      await tester.pumpWidget(
          const MaterialApp(home: SearchTab(initialQuery: 'passport')));
      await tester.pumpAndSettle();

      expect(find.byType(ConnectionErrorView), findsOneWidget);
      expect(find.text('Continue Offline'), findsNothing);
      expect(find.text('No matching documents found in vault.'), findsNothing);
    });

    testWidgets(
        'VaultTab shows ConnectionErrorView instead of empty vault when server fails',
        (tester) async {
      ApiService.testHttpClient = MockClient((req) async {
        throw const SocketException('Connection refused');
      });

      await tester.pumpWidget(const MaterialApp(home: VaultTab()));
      await tester.pumpAndSettle();

      expect(find.byType(ConnectionErrorView), findsOneWidget);
      expect(find.text('No documents found in vault'), findsNothing);
    });
  });
}
