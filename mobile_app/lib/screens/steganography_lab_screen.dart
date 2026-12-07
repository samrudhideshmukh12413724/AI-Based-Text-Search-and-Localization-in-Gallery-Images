import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../theme/app_theme.dart';

/// Pure-Dart educational LSB (Least Significant Bit) steganography helper.
/// Uses a synthetic, lossless 24-bit BMP sample image so the demo works
/// reliably offline and on all platforms (Android, iOS, Web) with no private data.
class LsbStegoDemoHelper {
  static const int width = 240;
  static const int height = 140;
  static const int _bmpHeaderSize = 54;

  /// Generates a clean synthetic sample image (24-bit uncompressed BMP)
  /// with a visible "SAMPLE" header and document lines.
  static Uint8List createSampleBmp() {
    const rowStride = width * 3; // 240 * 3 = 720 (already multiple of 4)
    const pixelDataSize = rowStride * height;
    const fileSize = _bmpHeaderSize + pixelDataSize;
    final bytes = Uint8List(fileSize);
    final header = ByteData.sublistView(bytes, 0, _bmpHeaderSize);

    // BMP File Header (14 bytes)
    bytes[0] = 0x42; // 'B'
    bytes[1] = 0x4D; // 'M'
    header.setUint32(2, fileSize, Endian.little);
    header.setUint32(10, _bmpHeaderSize, Endian.little);

    // DIB Header (BITMAPINFOHEADER, 40 bytes)
    header.setUint32(14, 40, Endian.little);
    header.setInt32(18, width, Endian.little);
    header.setInt32(22, height, Endian.little); // bottom-up
    header.setUint16(26, 1, Endian.little); // planes
    header.setUint16(28, 24, Endian.little); // 24-bit RGB
    header.setUint32(34, pixelDataSize, Endian.little);

    void setPixel(int x, int y, int r, int g, int b) {
      if (x < 0 || x >= width || y < 0 || y >= height) return;
      final bmpY = height - 1 - y;
      final idx = _bmpHeaderSize + bmpY * rowStride + x * 3;
      bytes[idx] = b;
      bytes[idx + 1] = g;
      bytes[idx + 2] = r;
    }

    // Fill soft off-white card background
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        setPixel(x, y, 248, 250, 252);
      }
    }

    // Outer border
    for (int x = 0; x < width; x++) {
      setPixel(x, 0, 203, 213, 225);
      setPixel(x, height - 1, 203, 213, 225);
    }
    for (int y = 0; y < height; y++) {
      setPixel(0, y, 203, 213, 225);
      setPixel(width - 1, y, 203, 213, 225);
    }

    // Top indigo banner
    for (int y = 0; y < 34; y++) {
      for (int x = 0; x < width; x++) {
        setPixel(x, y, 79, 70, 229);
      }
    }

    // Draw simple 5x7 pixel text "DEMO" in white on the banner
    _drawMiniWord(setPixel, 'DEMO', 16, 10, 255, 255, 255, scale: 2);

    // Draw simple placeholder "visible OCR text" lines on the card
    for (int y = 52; y < 60; y++) {
      for (int x = 20; x < 165; x++) {
        setPixel(x, y, 51, 65, 85);
      }
    }
    for (int y = 72; y < 78; y++) {
      for (int x = 20; x < 210; x++) {
        setPixel(x, y, 148, 163, 184);
      }
    }
    for (int y = 88; y < 94; y++) {
      for (int x = 20; x < 190; x++) {
        setPixel(x, y, 148, 163, 184);
      }
    }

    // Small teal badge at bottom-right
    for (int y = 106; y < 126; y++) {
      for (int x = 155; x < 224; x++) {
        setPixel(x, y, 13, 148, 136);
      }
    }

    return bytes;
  }

  static void _drawMiniWord(
    void Function(int x, int y, int r, int g, int b) setPixel,
    String word,
    int startX,
    int startY,
    int r,
    int g,
    int b, {
    int scale = 2,
  }) {
    const glyphs = <String, List<String>>{
      'D': ['1110', '1001', '1001', '1001', '1110'],
      'E': ['1111', '1000', '1110', '1000', '1111'],
      'M': ['1001', '1111', '1001', '1001', '1001'],
      'O': ['0110', '1001', '1001', '1001', '0110'],
    };
    var cursorX = startX;
    for (final ch in word.split('')) {
      final rows = glyphs[ch];
      if (rows != null) {
        for (int row = 0; row < rows.length; row++) {
          for (int col = 0; col < rows[row].length; col++) {
            if (rows[row][col] == '1') {
              for (int dy = 0; dy < scale; dy++) {
                for (int dx = 0; dx < scale; dx++) {
                  setPixel(
                    cursorX + col * scale + dx,
                    startY + row * scale + dy,
                    r,
                    g,
                    b,
                  );
                }
              }
            }
          }
        }
      }
      cursorX += 5 * scale + 2;
    }
  }

  /// Embeds [message] (null-terminated UTF-8) into the LSB of pixel bytes.
  /// Returns the new BMP bytes and the number of pixel channels modified.
  static ({Uint8List stegoBytes, int bitsUsed, int totalChannels}) embedMessage(
    Uint8List originalBmp,
    String message,
  ) {
    final trimmed = message;
    final payloadBytes = <int>[...utf8.encode(trimmed), 0]; // null-terminated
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

  /// Extracts a null-terminated UTF-8 message from the LSB of pixel bytes.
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
      if (byte == 0) {
        break;
      }
      extractedBytes.add(byte);
    }

    return utf8.decode(extractedBytes, allowMalformed: true).trim();
  }

  /// Decodes any PNG/image bytes to raw pixels and extracts either:
  /// 1. DLS1 header + UTF-8 + CRC32 (matches backend/app/steganography.py, BGR order)
  /// 2. Legacy null-terminated ASCII (ED25519_SIG: / ZK_HMAC / plain demo text)
  /// Falls back to BMP extraction if the bytes are a synthetic BMP.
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
      final byteData =
          await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      frame.image.dispose();
      codec.dispose();
      if (byteData == null) {
        return (found: false, text: '', format: 'Unreadable');
      }

      final rgba = byteData.buffer.asUint8List();
      final pixelCount = rgba.length ~/ 4;
      // OpenCV stores BGR; convert RGBA -> BGR LSB stream to match backend
      final bgrLsbs = Uint8List(pixelCount * 3);
      for (int p = 0; p < pixelCount; p++) {
        final r = rgba[p * 4];
        final g = rgba[p * 4 + 1];
        final b = rgba[p * 4 + 2];
        bgrLsbs[p * 3] = b & 1;
        bgrLsbs[p * 3 + 1] = g & 1;
        bgrLsbs[p * 3 + 2] = r & 1;
      }

      if (bgrLsbs.length >= 96) {
        int readByte(int byteOffset) {
          int val = 0;
          final base = byteOffset * 8;
          for (int bit = 0; bit < 8; bit++) {
            val = (val << 1) | bgrLsbs[base + bit];
          }
          return val;
        }

        // Check "DLS1" magic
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
              totalBytes * 8 <= bgrLsbs.length) {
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
              return (found: true, text: decoded, format: 'DLS1 UTF-8 + CRC32');
            }
          }
        }

        // Legacy ASCII fallback
        final maxBytes =
            (bgrLsbs.length ~/ 8) < 512 ? (bgrLsbs.length ~/ 8) : 512;
        final legacyBytes = <int>[];
        for (int i = 0; i < maxBytes; i++) {
          final b = readByte(i);
          if (b == 0) break;
          if ((b >= 32 && b <= 126) || b == 9 || b == 10 || b == 13) {
            legacyBytes.add(b);
          } else {
            break;
          }
        }
        final legacy = ascii.decode(legacyBytes, allowInvalid: true).trim();
        if (legacy.length >= 4 &&
            RegExp(r'[A-Za-z0-9]').hasMatch(legacy)) {
          return (found: true, text: legacy, format: 'Legacy ASCII LSB');
        }
      }
      return (found: false, text: '', format: 'None');
    } catch (_) {
      return (found: false, text: '', format: 'Error');
    }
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
  late final Uint8List _sampleBytes;
  final TextEditingController _messageController =
      TextEditingController(text: 'Hello, teacher!');

  Uint8List? _stegoBytes;
  int _bitsUsed = 0;
  int _totalChannels = 0;
  String? _revealedMessage;
  String? _errorText;

  Uint8List? _pickedEncryptedBytes;
  String? _pickedImageName;
  bool _decryptingPicked = false;
  bool? _pickedHasHiddenData;
  String? _pickedDecryptedText;
  String? _pickedFormat;

  @override
  void initState() {
    super.initState();
    _sampleBytes = LsbStegoDemoHelper.createSampleBmp();
  }

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  void _embedMessage() {
    final msg = _messageController.text;
    if (msg.trim().isEmpty) {
      setState(() {
        _errorText = 'Please enter a harmless classroom message first.';
      });
      return;
    }

    try {
      final result = LsbStegoDemoHelper.embedMessage(_sampleBytes, msg);
      setState(() {
        _stegoBytes = result.stegoBytes;
        _bitsUsed = result.bitsUsed;
        _totalChannels = result.totalChannels;
        _revealedMessage = null;
        _errorText = null;
      });
    } catch (e) {
      setState(() {
        _errorText = e.toString();
      });
    }
  }

  void _revealMessage() {
    if (_stegoBytes == null) return;
    final decoded = LsbStegoDemoHelper.extractMessage(_stegoBytes!);
    setState(() {
      _revealedMessage =
          decoded.isEmpty ? '(No hidden message detected)' : decoded;
    });
  }

  void _resetDemo() {
    setState(() {
      _messageController.text = 'Hello, teacher!';
      _stegoBytes = null;
      _bitsUsed = 0;
      _totalChannels = 0;
      _revealedMessage = null;
      _errorText = null;
      _pickedEncryptedBytes = null;
      _pickedImageName = null;
      _pickedHasHiddenData = null;
      _pickedDecryptedText = null;
      _pickedFormat = null;
    });
  }

  Future<void> _pickAndDecryptImage() async {
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      setState(() {
        _pickedEncryptedBytes = bytes;
        _pickedImageName = picked.name;
        _decryptingPicked = true;
        _pickedHasHiddenData = null;
        _pickedDecryptedText = null;
      });
      final res = await LsbStegoDemoHelper.decryptImageBytes(bytes);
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

  Future<void> _loadRealEncryptedSampleAndDecrypt() async {
    final encrypted =
        LsbStegoDemoHelper.embedMessage(_sampleBytes, 'Secret: Hello, teacher!');
    setState(() {
      _pickedEncryptedBytes = encrypted.stegoBytes;
      _pickedImageName = 'encrypted_sample.bmp';
      _decryptingPicked = true;
    });
    final res =
        await LsbStegoDemoHelper.decryptImageBytes(encrypted.stegoBytes);
    if (!mounted) return;
    setState(() {
      _decryptingPicked = false;
      _pickedHasHiddenData = res.found;
      _pickedDecryptedText = res.text;
      _pickedFormat = res.format;
    });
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
            tooltip: 'Reset demo',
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
                          'Classroom Demo: Steganography vs. OCR',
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
                    'This classroom demo shows how images can carry hidden text alongside visible document content.',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppTheme.textPrimary,
                      height: 1.4,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    '• OCR reads visible text drawn on the page (like "DEMO" or receipt totals).\n'
                    '• Steganography hides data inside the Least Significant Bit (LSB) of pixel colors so it isn’t normally visible.\n'
                    '• Transparency note: This lab uses only its own built-in sample image—do not hide private or sensitive information.',
                    style: TextStyle(
                      fontSize: 12,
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
                    'Decrypt & Reveal Hidden Text from Any Image',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Pick a lossless PNG image (or test with a pre-encrypted sample) to check if it carries hidden LSB data and decrypt it.',
                    style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed:
                              _decryptingPicked ? null : _pickAndDecryptImage,
                          icon: const Icon(Icons.image_search_rounded, size: 18),
                          label: const Text('Pick PNG'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.primary,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _decryptingPicked
                              ? null
                              : _loadRealEncryptedSampleAndDecrypt,
                          icon: const Icon(Icons.lock_open_rounded, size: 18),
                          label: const Text('Encrypted Sample'),
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_pickedEncryptedBytes != null) ...[
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.memory(
                        _pickedEncryptedBytes!,
                        height: 130,
                        width: double.infinity,
                        fit: BoxFit.contain,
                      ),
                    ),
                    if (_pickedImageName != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        _pickedImageName!,
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textMuted),
                      ),
                    ],
                  ],
                  if (_decryptingPicked) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                  ],
                  if (_pickedHasHiddenData != null) ...[
                    const SizedBox(height: 10),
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
                                : 'No hidden LSB steganography data found.',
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
                            const SizedBox(height: 4),
                            Text(
                              _pickedDecryptedText!,
                              style: const TextStyle(
                                fontSize: 14.5,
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
            const SizedBox(height: 16),

            // Step 1: Message Input & Embed Action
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
                    '1. Enter a harmless sample message',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _messageController,
                    maxLength: 80,
                    decoration: const InputDecoration(
                      hintText: 'Hello, teacher!',
                      prefixIcon: Icon(Icons.edit_note_rounded,
                          color: AppTheme.primary),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (_errorText != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _errorText!,
                      style: const TextStyle(
                        color: AppTheme.error,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _embedMessage,
                      icon: const Icon(Icons.lock_outline_rounded, size: 18),
                      label: const Text('Hide Message in Sample Image'),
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
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Step 2: Visual Comparison (Sample Image vs Resulting Stego Image)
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
                    '2. Compare Sample vs. Resulting Image',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            const Text(
                              'Original Sample',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.memory(
                                _sampleBytes,
                                fit: BoxFit.contain,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          children: [
                            const Text(
                              'Resulting Image',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (_stegoBytes != null)
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Image.memory(
                                  _stegoBytes!,
                                  fit: BoxFit.contain,
                                ),
                              )
                            else
                              Container(
                                height: 84,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF8FAFC),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: AppTheme.border),
                                ),
                                child: const Text(
                                  'Tap "Hide Message"\nabove',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.textMuted,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_stegoBytes != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'LSB bits modified: $_bitsUsed of $_totalChannels color channels '
                        '(${(_bitsUsed * 100 / _totalChannels).toStringAsFixed(2)}%). '
                        'Notice both images look identical to the human eye.',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Step 3: Reveal Hidden Message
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
                    '3. Reveal Hidden Message from Image',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _stegoBytes == null ? null : _revealMessage,
                      icon: const Icon(Icons.visibility_rounded, size: 18),
                      label: const Text('Reveal Hidden Message'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  if (_revealedMessage != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.successContainer,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFA7F3D0)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Revealed LSB Message:',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF065F46),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _revealedMessage!,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF064E3B),
                            ),
                          ),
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
