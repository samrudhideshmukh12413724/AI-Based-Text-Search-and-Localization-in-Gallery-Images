import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

class UpiPaymentInfo {
  final String vpa;
  final String? payeeName;

  const UpiPaymentInfo({required this.vpa, this.payeeName});

  static List<UpiPaymentInfo> extract({
    Map<String, dynamic>? entities,
    String qrPayload = '',
    String matchedText = '',
  }) {
    final metadata = entities?['qr_metadata'];
    final entries = metadata is List
        ? metadata.whereType<Map>()
        : metadata is Map
            ? [metadata]
            : const <Map>[];
    final vpas = <String>{};
    var payeeName = '';

    for (final entry in entries) {
      for (final key in ['vpa', 'upi_id']) {
        final value = entry[key];
        if (value is String && value.trim().isNotEmpty) {
          vpas.add(value.trim());
        }
      }
      for (final key in ['vpas', 'upi_ids']) {
        final value = entry[key];
        if (value is Iterable) {
          vpas.addAll(value
              .whereType<String>()
              .map((item) => item.trim())
              .where((item) => item.isNotEmpty));
        }
      }

      if (payeeName.isEmpty) {
        for (final key in [
          'payee_name',
          'merchant_name',
          'contact_name',
          'payees',
          'merchants',
        ]) {
          final value = entry[key];
          if (value is String && value.trim().isNotEmpty) {
            payeeName = value.trim();
            break;
          }
          if (value is Iterable) {
            payeeName = value
                .whereType<String>()
                .map((item) => item.trim())
                .firstWhere((item) => item.isNotEmpty, orElse: () => '');
            if (payeeName.isNotEmpty) break;
          }
        }
      }
    }

    final payload = '$qrPayload $matchedText';
    final vpaPattern = RegExp(
      r'\b([a-zA-Z0-9._-]{2,64}@(okhdfcbank|okaxis|oksbi|okicici|paytm|ybl|ibl|upi|axl|apl|sbi|hdfcbank))\b',
      caseSensitive: false,
    );
    vpas.addAll(
        vpaPattern.allMatches(payload).map((match) => match.group(1)!.trim()));

    if (payeeName.isEmpty) {
      final nameMatch = RegExp(
        r'(?:Merchant/Payee|Merchant|Payee):\s*([^|\]\n]+)',
        caseSensitive: false,
      ).firstMatch(qrPayload);
      payeeName = nameMatch?.group(1)?.trim() ?? '';
    }

    return vpas
        .map((vpa) => UpiPaymentInfo(
              vpa: vpa,
              payeeName: payeeName.isEmpty ? null : payeeName,
            ))
        .toList();
  }
}

Future<void> showUpiPaymentConfirmation(
  BuildContext context,
  UpiPaymentInfo payment,
) async {
  final recipient = payment.payeeName ?? 'Unverified recipient';
  final approved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Review UPI payment'),
      content: Text(
        'Recipient: $recipient\nUPI ID: ${payment.vpa}\n\n'
        'No payment will be made here. Verify the recipient and amount in your UPI app before approving.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Continue to UPI app'),
        ),
      ],
    ),
  );
  if (approved != true) return;

  final uri = Uri(
    scheme: 'upi',
    host: 'pay',
    queryParameters: {
      'pa': payment.vpa,
      if (payment.payeeName != null) 'pn': payment.payeeName!,
      'cu': 'INR',
    },
  );
  try {
    if (await canLaunchUrl(uri) &&
        await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      return;
    }
  } on PlatformException catch (error) {
    debugPrint('[DocuLens UPI] Could not open payment app: ${error.code}');
  }

  await Clipboard.setData(ClipboardData(text: payment.vpa));
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('UPI ID copied. Verify the recipient before paying.'),
      ),
    );
  }
}
