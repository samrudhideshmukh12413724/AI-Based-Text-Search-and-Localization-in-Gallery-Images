import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/api_service.dart';
import '../theme/app_theme.dart';

/// Pure-Dart LSB (Least Significant Bit) steganography decoder/encoder helper.
/// Supports:
/// 1. DLS1 format: magic "DLS1" + 4-byte BE length + UTF-8 bytes + 4-byte CRC32
///    (matches backend/app/steganography.py).
/// 2. Legacy null-terminated ASCII LSB payloads.
/// 3. Synthetic 24-bit BMP LSB payloads.
class LsbStegoDemoHelper {
  static const int width = 240;
  static const int height = 140;
  static const int _bmpHeaderSize = 54;

  static Uint8List createSampleBmp() {
    const rowStride = width * 3;
    const pixelDataSize = rowStride * height;
    const fileSize = _bmpHeaderSize + pixelDataSize;
    final bytes = Uint8List(fileSize);
    final header = ByteData.sublistView(bytes, 0, _bmpHeaderSize);

    bytes[0] = 0x42;
    bytes[1] = 0x4D;
    header.setUint32(2, fileSize, Endian.little);
    header.setUint32(10, _bmpHeaderSize, Endian.little);

    header.setUint32(14, 40, Endian.little);
    header.setInt32(18, width, Endian.little);
    header.setInt32(22, height, Endian.little);
    header.setUint16(26, 1, Endian.little);
    header.setUint16(28, 24, Endian.little);
    header.setUint32(34, pixelDataSize, Endian.little);

    for (int i = _bmpHeaderSize; i < fileSize; i += 3) {
      bytes[i] = 248;
      bytes[i + 1] = 250;
      bytes[i + 2] = 252;
    }
    return bytes;
  }

  static ({Uint8List stegoBytes, int bitsUsed, int totalChannels}) embedMessage(
    Uint8List originalBmp,
    String message,
  ) {
    final payloadBytes = <int>[...utf8.encode(message), 0];
    final totalChannels = originalBmp.length - _bmpHeaderSize;
    final bitsNeeded = payloadBytes.length * 8;

    if (bitsNeeded > totalChannels) {
      throw ArgumentError(
        'Message is too long ($bitsNeeded bits needed, $totalChannels available).',
      );
    }

    final out = Uint8List.fromList(originalBmp);
    int bitIndex = 0;
    for (final byte in payloadBytes) {
      for (int bitPos = 7; bitPos >= 0; bitPos--) {
        final bit = (byte >> bitPos) & 1;
        final pixelIdx = _bmpHeaderSize + bitIndex;
        out[pixelIdx] = (out[pixelIdx] & 0xFE) | bit;
        bitIndex++;
      }
    }

    return (
      stegoBytes: out,
      bitsUsed: bitsNeeded,
      totalChannels: totalChannels,
    );
  }

  static String extractMessage(Uint8List stegoBmp) {
    if (stegoBmp.length <= _bmpHeaderSize) return '';

    final extractedBytes = <int>[];
    final maxBytes = (stegoBmp.length - _bmpHeaderSize) ~/ 8;
    final limit = maxBytes < 512 ? maxBytes : 512;

    for (int i = 0; i < limit; i++) {
      int byte = 0;
      for (int bitPos = 0; bitPos < 8; bitPos++) {
        final pixelIdx = _bmpHeaderSize + i * 8 + bitPos;
        final bit = stegoBmp[pixelIdx] & 1;
        byte = (byte << 1) | bit;
      }
      if (byte == 0) break;
      extractedBytes.add(byte);
    }

    return utf8.decode(extractedBytes, allowMalformed: true).trim();
  }

  /// Decodes raw PNG/BMP/JPEG/WebP image bytes and extracts hidden steganography data.
  static Future<({bool found, String text, String format})> decryptImageBytes(
    Uint8List imageBytes,
  ) async {
    if (imageBytes.length > _bmpHeaderSize &&
        imageBytes[0] == 0x42 &&
        imageBytes[1] == 0x4D) {
      final msg = extractMessage(imageBytes);
      return (
        found: msg.isNotEmpty,
        text: msg,
        format: msg.isNotEmpty ? 'BMP LSB' : 'None',
      );
    }

    try {
      final codec = await ui.instantiateImageCodec(imageBytes);
      final frame = await codec.getNextFrame();
      final byteData = await frame.image
          .toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      frame.image.dispose();
      codec.dispose();
      if (byteData == null) {
        return (found: false, text: '', format: 'Unreadable');
      }

      final rgba = byteData.buffer.asUint8List();
      final pixelCount = rgba.length ~/ 4;
      final bgrLsbs = Uint8List(pixelCount * 3);
      final rgbLsbs = Uint8List(pixelCount * 3);
      final rgbaLsbs = Uint8List(pixelCount * 4);
      final bgraLsbs = Uint8List(pixelCount * 4);
      final rLsbs = Uint8List(pixelCount);
      final gLsbs = Uint8List(pixelCount);
      final bLsbs = Uint8List(pixelCount);

      for (int p = 0; p < pixelCount; p++) {
        final r = rgba[p * 4] & 1;
        final g = rgba[p * 4 + 1] & 1;
        final b = rgba[p * 4 + 2] & 1;
        final a = rgba[p * 4 + 3] & 1;

        bgrLsbs[p * 3] = b;
        bgrLsbs[p * 3 + 1] = g;
        bgrLsbs[p * 3 + 2] = r;

        rgbLsbs[p * 3] = r;
        rgbLsbs[p * 3 + 1] = g;
        rgbLsbs[p * 3 + 2] = b;

        rgbaLsbs[p * 4] = r;
        rgbaLsbs[p * 4 + 1] = g;
        rgbaLsbs[p * 4 + 2] = b;
        rgbaLsbs[p * 4 + 3] = a;

        bgraLsbs[p * 4] = b;
        bgraLsbs[p * 4 + 1] = g;
        bgraLsbs[p * 4 + 2] = r;
        bgraLsbs[p * 4 + 3] = a;

        rLsbs[p] = r;
        gLsbs[p] = g;
        bLsbs[p] = b;
      }

      final candidates = <({String label, Uint8List bits})>[
        (label: 'BGR', bits: bgrLsbs),
        (label: 'RGB', bits: rgbLsbs),
        (label: 'RGBA', bits: rgbaLsbs),
        (label: 'BGRA', bits: bgraLsbs),
        (label: 'R-Channel', bits: rLsbs),
        (label: 'G-Channel', bits: gLsbs),
        (label: 'B-Channel', bits: bLsbs),
      ];

      for (final candidate in candidates) {
        final decodedMsb = _tryExtractFromBitStream(
          candidate.bits,
          candidate.label,
          lsbFirst: false,
        );
        if (decodedMsb.found) {
          return decodedMsb;
        }
        final decodedLsb = _tryExtractFromBitStream(
          candidate.bits,
          '${candidate.label} LSB-first',
          lsbFirst: true,
        );
        if (decodedLsb.found) {
          return decodedLsb;
        }
      }

      final chunkText = _extractPngTextChunk(imageBytes);
      if (chunkText.isNotEmpty) {
        return (found: true, text: chunkText, format: 'PNG tEXt Metadata');
      }

      final jpegText = _extractJpegHiddenText(imageBytes);
      if (jpegText.isNotEmpty) {
        return (found: true, text: jpegText, format: 'JPEG Metadata / Trailer');
      }

      return (found: false, text: '', format: 'None');
    } catch (_) {
      return (found: false, text: '', format: 'Error');
    }
  }

  static String _extractJpegHiddenText(Uint8List bytes) {
    if (bytes.length < 4 ||
        bytes[0] != 0xFF ||
        bytes[1] != 0xD8 ||
        bytes[2] != 0xFF) {
      return '';
    }

    // 1. Check JPEG COM (0xFFFE) comment segments
    int i = 2;
    while (i + 4 <= bytes.length) {
      if (bytes[i] != 0xFF) break;
      final marker = bytes[i + 1];
      if (marker == 0xDA || marker == 0xD9) break; // SOS or EOI
      if (marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      final segLen = (bytes[i + 2] << 8) | bytes[i + 3];
      if (segLen < 2 || i + 2 + segLen > bytes.length) break;
      if (marker == 0xFE && segLen > 2) {
        final commentBytes = bytes.sublist(i + 4, i + 2 + segLen);
        final text = utf8
            .decode(commentBytes, allowMalformed: true)
            .replaceAll('\x00', '')
            .trim();
        if (text.length >= 4 &&
            RegExp(r'[A-Za-z0-9]').hasMatch(text) &&
            !text.toLowerCase().startsWith('crea') &&
            !text.toLowerCase().contains('lavc')) {
          return text;
        }
      }
      i += 2 + segLen;
    }

    // 2. Check bytes appended after JPEG EOI (0xFFD9)
    for (int j = bytes.length - 2; j >= 2; j--) {
      if (bytes[j] == 0xFF && bytes[j + 1] == 0xD9) {
        if (j + 2 < bytes.length) {
          final trailer = bytes.sublist(j + 2);
          final printable = trailer
              .where((b) => (b >= 32 && b <= 126) || b == 9 || b == 10 || b == 13)
              .toList();
          if (printable.length >= 4 && printable.length >= trailer.length ~/ 2) {
            final text = ascii.decode(printable, allowInvalid: true).trim();
            if (text.length >= 4 && RegExp(r'[A-Za-z0-9]').hasMatch(text)) {
              return text;
            }
          }
        }
        break;
      }
    }
    return '';
  }

  static String _extractPngTextChunk(Uint8List bytes) {
    // PNG signature: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length < 33 ||
        bytes[0] != 0x89 ||
        bytes[1] != 0x50 ||
        bytes[2] != 0x4E ||
        bytes[3] != 0x47) {
      return '';
    }
    const ignoredKeys = {
      'software',
      'dpi',
      'xml:com.adobe.xmp',
      'creation time',
      'date:create',
      'date:modify',
    };
    int offset = 8;
    while (offset + 12 <= bytes.length) {
      final len = (bytes[offset] << 24) |
          (bytes[offset + 1] << 16) |
          (bytes[offset + 2] << 8) |
          bytes[offset + 3];
      if (len < 0 || offset + 12 + len > bytes.length) break;
      final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
      if (type == 'tEXt') {
        final data = bytes.sublist(offset + 8, offset + 8 + len);
        final sep = data.indexOf(0);
        if (sep > 0 && sep + 1 < data.length) {
          final key = ascii.decode(data.sublist(0, sep), allowInvalid: true).trim().toLowerCase();
          final val = utf8.decode(data.sublist(sep + 1), allowMalformed: true).trim();
          if (!ignoredKeys.contains(key) &&
              val.length >= 4 &&
              RegExp(r'[A-Za-z0-9]').hasMatch(val)) {
            return val;
          }
        }
      } else if (type == 'IEND') {
        break;
      }
      offset += 12 + len;
    }
    return '';
  }

  static ({bool found, String text, String format}) _tryExtractFromBitStream(
    Uint8List lsbStream,
    String channelLabel, {
    bool lsbFirst = false,
  }) {
    if (lsbStream.length < 96) {
      return (found: false, text: '', format: 'None');
    }

    int readByte(int byteOffset) {
      int val = 0;
      final base = byteOffset * 8;
      if (lsbFirst) {
        for (int bit = 0; bit < 8; bit++) {
          val |= (lsbStream[base + bit] << bit);
        }
      } else {
        for (int bit = 0; bit < 8; bit++) {
          val = (val << 1) | lsbStream[base + bit];
        }
      }
      return val;
    }

    // 1. Check "DLS1" magic + 4-byte length + UTF-8 + 4-byte CRC32
    if (readByte(0) == 0x44 &&
        readByte(1) == 0x4C &&
        readByte(2) == 0x53 &&
        readByte(3) == 0x31) {
      final len = (readByte(4) << 24) |
          (readByte(5) << 16) |
          (readByte(6) << 8) |
          readByte(7);
      final totalBytes = 8 + len + 4;
      if (len >= 0 &&
          len <= 1000000 &&
          totalBytes * 8 <= lsbStream.length) {
        final payload = Uint8List(len);
        for (int i = 0; i < len; i++) {
          payload[i] = readByte(8 + i);
        }
        final storedCrc = (readByte(8 + len) << 24) |
            (readByte(8 + len + 1) << 16) |
            (readByte(8 + len + 2) << 8) |
            readByte(8 + len + 3);
        if (_crc32(payload) == (storedCrc & 0xFFFFFFFF)) {
          final decoded = utf8.decode(payload, allowMalformed: true);
          return (
            found: true,
            text: decoded,
            format: 'DLS1 $channelLabel UTF-8 + CRC32'
          );
        }
      }
    }

    // 2. Legacy / standard null-terminated or delimiter-terminated ASCII LSB
    final maxBytes =
        (lsbStream.length ~/ 8) < 512 ? (lsbStream.length ~/ 8) : 512;
    final legacyBytes = <int>[];
    bool foundNullTerminator = false;
    for (int i = 0; i < maxBytes; i++) {
      final b = readByte(i);
      if (b == 0) {
        foundNullTerminator = true;
        break;
      }
      if ((b >= 32 && b <= 126) || b == 9 || b == 10 || b == 13) {
        legacyBytes.add(b);
      } else {
        break;
      }
    }

    var legacy = ascii.decode(legacyBytes, allowInvalid: true);
    bool foundDelimiter = false;
    const delimiters = ['#####', '====', '<<END>>', '[END]', r'$t3g0'];
    for (final delim in delimiters) {
      final idx = legacy.indexOf(delim);
      if (idx != -1) {
        legacy = legacy.substring(0, idx);
        foundDelimiter = true;
        break;
      }
    }
    legacy = legacy.trim();

    final hasCryptoPrefix =
        legacy.startsWith('ED25519_SIG:') || legacy.startsWith('ZK_HMAC');
    final isRepeatedNoise =
        legacy.isNotEmpty && RegExp(r'^(.)\1+$').hasMatch(legacy);

    if (!isRepeatedNoise &&
        (foundNullTerminator || foundDelimiter || hasCryptoPrefix) &&
        legacy.length >= 4 &&
        RegExp(r'[A-Za-z0-9]').hasMatch(legacy)) {
      return (
        found: true,
        text: legacy,
        format: '$channelLabel ASCII LSB'
      );
    }

    return (found: false, text: '', format: 'None');
  }

  static int _crc32(Uint8List data) {
    int crc = 0xFFFFFFFF;
    for (final b in data) {
      crc ^= b;
      for (int i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : (crc >> 1);
      }
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }
}

class SteganographyLabScreen extends StatefulWidget {
  const SteganographyLabScreen({super.key});

  @override
  State<SteganographyLabScreen> createState() => _SteganographyLabScreenState();
}

class _SteganographyLabScreenState extends State<SteganographyLabScreen> {
  final TextEditingController _fernetKeyController = TextEditingController();
  Uint8List? _pickedEncryptedBytes;
  String? _pickedImageName;
  bool _decryptingPicked = false;
  bool? _pickedHasHiddenData;
  String? _pickedDecryptedText;
  String? _pickedFormat;

  @override
  void dispose() {
    _fernetKeyController.dispose();
    super.dispose();
  }

  void _resetDemo() {
    setState(() {
      _pickedEncryptedBytes = null;
      _pickedImageName = null;
      _decryptingPicked = false;
      _pickedHasHiddenData = null;
      _pickedDecryptedText = null;
      _pickedFormat = null;
      _fernetKeyController.clear();
    });
  }

  Future<void> _pickAndDecryptImage() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final picked = result.files.first;
      Uint8List? bytes = picked.bytes;
      if (bytes == null && picked.path != null) {
        bytes = await File(picked.path!).readAsBytes();
      }
      if (bytes == null) return;

      setState(() {
        _pickedEncryptedBytes = bytes;
        _pickedImageName = picked.name;
        _decryptingPicked = true;
        _pickedHasHiddenData = null;
        _pickedDecryptedText = null;
      });

      // Try server-side stego decoder first so backend improvements apply immediately without APK rebuilds,
      // then fall back to local on-device LSB/chunk decoding.
      ({bool found, String text, String format}) res =
          await _tryServerDecrypt(bytes, picked.name);
      if (!res.found) {
        res = await LsbStegoDemoHelper.decryptImageBytes(bytes);
      }
      if (!mounted) return;
      setState(() {
        _decryptingPicked = false;
        _pickedHasHiddenData = res.found;
        _pickedDecryptedText = res.text;
        _pickedFormat = res.format;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _decryptingPicked = false;
        _pickedHasHiddenData = false;
        _pickedDecryptedText = 'Failed to inspect image: $e';
      });
    }
  }

  Future<({bool found, String text, String format})> _tryServerDecrypt(
    Uint8List bytes,
    String fileName,
  ) async {
    try {
      final base = ApiService.baseUrl.replaceAll(RegExp(r'/+$'), '');
      final req = http.MultipartRequest('POST', Uri.parse('$base/stego/decrypt'))
        ..files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: fileName),
        );
      final keyText = _fernetKeyController.text.trim();
      if (keyText.isNotEmpty) {
        req.fields['fernet_key'] = keyText;
      }
      final streamed = await req.send().timeout(const Duration(seconds: 8));
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode == 200) {
        final data = jsonDecode(body) as Map<String, dynamic>;
        if (data['found'] == true &&
            (data['text'] as String? ?? '').trim().isNotEmpty) {
          return (
            found: true,
            text: (data['text'] as String).trim(),
            format: (data['format'] as String?) ?? 'Server Stego Engine',
          );
        }
      }
    } catch (_) {}
    return (found: false, text: '', format: 'None');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text(
          'Steganography Lab',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        actions: [
          IconButton(
            tooltip: 'Clear',
            onPressed: _resetDemo,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Educational Introduction Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFFEEF2FF), Color(0xFFF0FDFA)],
                  ),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFC7D2FE)),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.school_rounded, color: AppTheme.primary),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Steganography vs. OCR',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 8),
                    Text(
                      '• OCR reads visible text drawn on the page.\n'
                      '• Steganography hides data inside the Least Significant Bit (LSB) of pixel colors.\n'
                      '• Select any lossless PNG image below to inspect and decrypt its hidden text.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.textSecondary,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Real Image Decrypt & Reveal Card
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
                      'Inspect & Decrypt Encrypted Image',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Choose any PNG, JPG, JPEG, or BMP image from your device to inspect pixel LSBs, Fernet tokens, PNG tEXt chunks, and JPEG metadata/trailers.',
                      style:
                          TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _fernetKeyController,
                      decoration: InputDecoration(
                        labelText: 'Fernet Key (optional)',
                        hintText: 'Paste 44-char Fernet key if image is Fernet-encrypted',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace'),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed:
                            _decryptingPicked ? null : _pickAndDecryptImage,
                        icon:
                            const Icon(Icons.image_search_rounded, size: 18),
                        label: const Text('Pick Encrypted Image (PNG / JPG / JPEG)'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    if (_pickedEncryptedBytes != null) ...[
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.memory(
                          _pickedEncryptedBytes!,
                          height: 180,
                          width: double.infinity,
                          fit: BoxFit.contain,
                        ),
                      ),
                      if (_pickedImageName != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          _pickedImageName!,
                          style: const TextStyle(
                              fontSize: 11.5, color: AppTheme.textMuted),
                        ),
                      ],
                    ],
                    if (_decryptingPicked) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(),
                    ],
                    if (_pickedHasHiddenData != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: _pickedHasHiddenData!
                              ? AppTheme.successContainer
                              : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _pickedHasHiddenData!
                                ? const Color(0xFFA7F3D0)
                                : AppTheme.border,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _pickedHasHiddenData!
                                  ? 'Decrypted Hidden Text (${_pickedFormat ?? 'LSB'}):'
                                  : (_pickedFormat != null &&
                                          _pickedFormat!.startsWith('JPEG'))
                                      ? _pickedFormat!
                                      : 'No hidden LSB steganography data found in this image.',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: _pickedHasHiddenData!
                                    ? const Color(0xFF065F46)
                                    : AppTheme.textSecondary,
                              ),
                            ),
                            if (_pickedHasHiddenData! &&
                                (_pickedDecryptedText ?? '').isNotEmpty) ...[
                              const SizedBox(height: 6),
                              SelectableText(
                                _pickedDecryptedText!,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF064E3B),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
