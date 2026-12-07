import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_image_search/services/api_service.dart';

const _demoBuild =
    bool.fromEnvironment('DOCULENS_DEMO_BUILD', defaultValue: false);
const _demoApiUrl = String.fromEnvironment('DOCULENS_DEMO_API_URL');

void main() {
  test('uses the build-specific endpoint without changing saved preferences',
      () async {
    const savedUrl = 'http://127.0.0.1:8000';
    SharedPreferences.setMockInitialValues({
      'doculens_custom_ip': savedUrl,
    });
    FlutterSecureStorage.setMockInitialValues({});
    await ApiService.resetStateForTesting();

    await ApiService.init();

    final preferences = await SharedPreferences.getInstance();
    if (_demoBuild) {
      expect(_demoApiUrl, isNotEmpty);
      expect(ApiService.baseUrl, _demoApiUrl);
      expect(ApiService.candidateUrls, [_demoApiUrl]);
      expect(preferences.getString('doculens_custom_ip'), savedUrl);
    } else {
      expect(ApiService.baseUrl, ApiService.defaultLiveTunnelUrl);
      expect(ApiService.candidateUrls, [ApiService.defaultLiveTunnelUrl]);
      expect(preferences.containsKey('doculens_custom_ip'), isFalse);
    }

    await ApiService.resetStateForTesting();
  });
}
