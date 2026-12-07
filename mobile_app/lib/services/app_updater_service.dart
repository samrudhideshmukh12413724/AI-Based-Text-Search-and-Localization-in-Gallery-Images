import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'api_service.dart';

class AppUpdateInfo {
  final bool updateAvailable;
  final String versionName;
  final int versionCode;
  final int currentVersionCode;
  final int sizeBytes;
  final String apkUrl;

  const AppUpdateInfo({
    required this.updateAvailable,
    required this.versionName,
    required this.versionCode,
    required this.currentVersionCode,
    required this.sizeBytes,
    required this.apkUrl,
  });
}

class AppUpdaterService {
  static const MethodChannel _channel =
      MethodChannel('com.example.ai_image_search/app_updater');

  static bool _promptedThisSession = false;

  static Future<({int versionCode, String versionName})> getLocalVersion() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('getAppVersionCode');
      return (
        versionCode: (res?['versionCode'] as int?) ?? 1,
        versionName: (res?['versionName'] as String?) ?? '1.0.0',
      );
    } catch (_) {
      return (versionCode: 1, versionName: '1.0.0');
    }
  }

  static Future<AppUpdateInfo?> checkForUpdate({String? baseUrl}) async {
    try {
      final root = (baseUrl ?? ApiService.baseUrl).replaceAll(RegExp(r'/+$'), '');
      final local = await getLocalVersion();
      final resp = await http
          .get(Uri.parse('$root/app/version'))
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return null;

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (data['available'] != true) return null;

      final serverCode = (data['version_code'] as num?)?.toInt() ?? 1;
      final serverName = (data['version_name'] as String?) ?? '1.0.0';
      final sizeBytes = (data['size_bytes'] as num?)?.toInt() ?? 0;
      final apkPath = (data['apk_url'] as String?) ?? '/download/apk';
      final fullApkUrl = apkPath.startsWith('http') ? apkPath : '$root$apkPath';

      return AppUpdateInfo(
        updateAvailable: serverCode > local.versionCode,
        versionName: serverName,
        versionCode: serverCode,
        currentVersionCode: local.versionCode,
        sizeBytes: sizeBytes,
        apkUrl: fullApkUrl,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> downloadAndInstall(
    String apkUrl, {
    required void Function(double progress) onProgress,
  }) async {
    final updatesDir = await _channel.invokeMethod<String>('getUpdatesDir');
    if (updatesDir == null || updatesDir.isEmpty) {
      throw Exception('Unable to access app update cache directory.');
    }
    final targetFile = File('$updatesDir/DocuLens_AI_App.apk');
    if (await targetFile.exists()) {
      await targetFile.delete();
    }

    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(apkUrl));
      final streamed = await client.send(req).timeout(const Duration(seconds: 30));
      if (streamed.statusCode != 200) {
        throw Exception('Server returned HTTP ${streamed.statusCode}');
      }

      final total = streamed.contentLength ?? 0;
      int received = 0;
      final sink = targetFile.openWrite();
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
      await sink.close();

      if (total > 0 && received != total) {
        await targetFile.delete();
        throw Exception(
          'Download interrupted ($received of $total bytes received). Please try again.',
        );
      }

      final raf = await targetFile.open();
      final magic = await raf.read(2);
      await raf.close();
      if (magic.length < 2 || magic[0] != 0x50 || magic[1] != 0x4B) {
        await targetFile.delete();
        throw Exception('Downloaded file is not a valid APK archive.');
      }

      onProgress(1.0);

      final installStatus = await _channel.invokeMethod<String>(
        'installApk',
        {'path': targetFile.absolute.path},
      );
      if (installStatus == 'PERMISSION_NEEDED') {
        throw Exception(
          'Please enable "Allow from this source" in Android Settings, then tap Update Now again.',
        );
      }
    } finally {
      client.close();
    }
  }

  static Future<void> checkAndPromptIfNeeded(
    BuildContext context, {
    bool manual = false,
  }) async {
    if (!manual && _promptedThisSession) return;
    final info = await checkForUpdate();
    if (!context.mounted) return;

    if (info == null) {
      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not reach update server.')),
        );
      }
      return;
    }

    if (!info.updateAvailable) {
      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('You are on the latest version (v${info.versionName}).'),
          ),
        );
      }
      return;
    }

    _promptedThisSession = true;
    final sizeMb = info.sizeBytes > 0
        ? ' (${(info.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB)'
        : '';

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _UpdateProgressDialog(info: info, sizeLabel: sizeMb),
    );
  }
}

class _UpdateProgressDialog extends StatefulWidget {
  final AppUpdateInfo info;
  final String sizeLabel;

  const _UpdateProgressDialog({
    required this.info,
    required this.sizeLabel,
  });

  @override
  State<_UpdateProgressDialog> createState() => _UpdateProgressDialogState();
}

class _UpdateProgressDialogState extends State<_UpdateProgressDialog> {
  bool _downloading = false;
  double _progress = 0;
  String? _error;

  Future<void> _startUpdate() async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _error = null;
    });
    try {
      await AppUpdaterService.downloadAndInstall(
        widget.info.apkUrl,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = false;
          _error = 'Update failed: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Update Available (v${widget.info.versionName})'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _downloading
                ? 'Downloading update${widget.sizeLabel}... ${(_progress * 100).toStringAsFixed(0)}%'
                : 'A newer version of DocuLens AI is ready${widget.sizeLabel}. Tap Update Now to install it directly inside the app.',
          ),
          if (_downloading) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: _progress > 0 ? _progress : null),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: const TextStyle(color: Colors.red, fontSize: 12),
            ),
          ],
        ],
      ),
      actions: [
        if (!_downloading)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Later'),
          ),
        ElevatedButton(
          onPressed: _downloading ? null : _startUpdate,
          child: Text(_downloading ? 'Downloading...' : 'Update Now'),
        ),
      ],
    );
  }
}
