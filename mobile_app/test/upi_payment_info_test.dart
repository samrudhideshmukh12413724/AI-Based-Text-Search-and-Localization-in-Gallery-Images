import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_image_search/screens/document_detail_screen.dart';
import 'package:ai_image_search/services/upi_payment_info.dart';

void main() {
  test('extracts payee and VPA from backend map-shaped QR metadata', () {
    final payments = UpiPaymentInfo.extract(
      entities: {
        'qr_metadata': {
          'payees': ['Samrudhi'],
          'merchants': ['Samrudhi'],
          'vpas': ['samrudhi@okaxis'],
        },
      },
    );

    expect(payments, hasLength(1));
    expect(payments.single.payeeName, 'Samrudhi');
    expect(payments.single.vpa, 'samrudhi@okaxis');
  });

  test('extracts payee details from an enriched UPI QR payload', () {
    final payments = UpiPaymentInfo.extract(
      qrPayload: 'upi://pay?pa=samrudhi%40okaxis&pn=Samrudhi&cu=INR '
          '[UPI Payment Info: Merchant/Payee: Samrudhi | UPI VPA: samrudhi@okaxis]',
    );

    expect(payments, hasLength(1));
    expect(payments.single.payeeName, 'Samrudhi');
    expect(payments.single.vpa, 'samrudhi@okaxis');
  });

  test('does not make up a payee name when QR metadata has only a VPA', () {
    final payments = UpiPaymentInfo.extract(
      entities: {
        'qr_metadata': {
          'vpas': ['unknown@okaxis'],
        },
      },
    );

    expect(payments.single.payeeName, isNull);
  });

  testWidgets('scanned UPI QR shows the identified payee in document details',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DocumentDetailScreen(
          title: 'Samrudhi QR',
          imageUrl: '',
          extractedText: 'Samrudhi',
          qrPayload: 'upi://pay?pa=samrudhi%40okaxis&pn=Samrudhi&cu=INR',
          entities: const {
            'qr_metadata': {
              'payees': ['Samrudhi'],
              'vpas': ['samrudhi@okaxis'],
            },
          },
          testImageBuilder: (_, __) => const SizedBox(
            width: 100,
            height: 100,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Review payment to Samrudhi'), findsOneWidget);
  });
}
