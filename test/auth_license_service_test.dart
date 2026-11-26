import 'package:app_thu_cuoc/services/auth_license_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('builds a 14-day trial profile with the required fields', () {
    final now = DateTime.utc(2026, 11, 26, 6);
    final profile = AuthLicenseService.trialProfileData(
      fullName: '  Nguyễn An  ',
      email: '  an@example.com ',
      deviceId: 'install:device-1',
      now: now,
    );

    expect(profile.keys.toSet(), {
      'ho_ten',
      'email',
      'expire_at',
      'is_active',
      'active_device_id',
    });
    expect(profile['ho_ten'], 'Nguyễn An');
    expect(profile['email'], 'an@example.com');
    expect(
      profile['expire_at'],
      Timestamp.fromDate(DateTime.utc(2026, 12, 10, 6)),
    );
    expect(profile['is_active'], isTrue);
    expect(profile['active_device_id'], 'install:device-1');
  });

  test(
    'builds a VietQR payment link with the configured plan and reference',
    () {
      final paymentUri = AuthLicenseService.vietQrPaymentUri(
        'Abcdefgh12',
        email: 'account@example.com',
      );

      expect(paymentUri.host, 'img.vietqr.io');
      expect(paymentUri.path, '/image/970423-0962654222-compact2.png');
      expect(paymentUri.queryParameters['amount'], '30000');
      expect(paymentUri.queryParameters['addInfo'], 'account@example.com');
      expect(paymentUri.queryParameters['accountName'], 'NGUYEN HUU HOANG');
    },
  );

  test('allows offline use only inside the expiry and seven-day window', () {
    final lastOnlineAt = DateTime.utc(2026, 11, 26, 6);
    final expireAt = DateTime.utc(2026, 12, 10, 6);

    expect(
      () => AuthLicenseService.validateOfflineWindow(
        now: lastOnlineAt.add(const Duration(days: 7)),
        expireAt: expireAt,
        lastOnlineAt: lastOnlineAt,
      ),
      returnsNormally,
    );
    expect(
      () => AuthLicenseService.validateOfflineWindow(
        now: expireAt.add(const Duration(seconds: 1)),
        expireAt: expireAt,
        lastOnlineAt: lastOnlineAt,
      ),
      throwsA(isA<LicenseExpiredException>()),
    );
    expect(
      () => AuthLicenseService.validateOfflineWindow(
        now: lastOnlineAt.subtract(const Duration(seconds: 1)),
        expireAt: expireAt,
        lastOnlineAt: lastOnlineAt,
      ),
      throwsA(isA<LicenseAccessException>()),
    );
    expect(
      () => AuthLicenseService.validateOfflineWindow(
        now: lastOnlineAt.add(const Duration(days: 7, seconds: 1)),
        expireAt: expireAt,
        lastOnlineAt: lastOnlineAt,
      ),
      throwsA(isA<LicenseAccessException>()),
    );
  });
}
