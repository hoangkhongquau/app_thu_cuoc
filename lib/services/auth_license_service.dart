import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'google_account_service.dart';

class LicenseAccessException implements Exception {
  const LicenseAccessException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LicenseExpiredException extends LicenseAccessException {
  const LicenseExpiredException(super.message);
}

class AuthLicenseService {
  AuthLicenseService._()
    : _auth = FirebaseAuth.instance,
      _firestore = FirebaseFirestore.instance,
      _deviceInfo = DeviceInfoPlugin();

  static final AuthLicenseService instance = AuthLicenseService._();
  static const trialDuration = Duration(days: 14);
  static const maxOfflinePeriod = Duration(days: 7);
  static const renewalAmountVnd = 30000;
  static const renewalDurationDays = 30;
  static const renewalBankName = 'TPBank';
  static const renewalAccountNumber = '0962654222';
  static const renewalAccountName = 'NGUYEN HUU HOANG';
  static const _vietQrBankBin = '970423';
  static const _serverReadTimeout = Duration(seconds: 10);
  static const _deviceIdPreferenceKey = 'app_active_device_id';
  static const _licenseCachePrefix = 'auth_license_cache';

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final DeviceInfoPlugin _deviceInfo;
  Completer<void>? _pendingAuthenticationSetup;

  static Map<String, Object> trialProfileData({
    required String deviceId,
    DateTime? now,
  }) {
    return {
      'expire_at': Timestamp.fromDate(
        (now ?? DateTime.now()).add(trialDuration).toUtc(),
      ),
      'is_active': true,
      'active_device_id': deviceId,
    };
  }

  Future<UserCredential> register({
    required String fullName,
    required String email,
    required String password,
  }) async {
    final normalizedName = fullName.trim();
    final normalizedEmail = email.trim();
    if (normalizedName.isEmpty) {
      throw ArgumentError.value(fullName, 'fullName', 'Name is required.');
    }

    final deviceId = await getActiveDeviceId();
    final pending = _startAuthenticationSetup();
    UserCredential? credential;
    var succeeded = false;
    try {
      credential = await _auth.createUserWithEmailAndPassword(
        email: normalizedEmail,
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw StateError('Firebase created an account without a user.');
      }

      final registeredAt = DateTime.now().toUtc();
      final expireAt = registeredAt.add(trialDuration);
      await _firestore
          .collection('users')
          .doc(user.uid)
          .set(trialProfileData(deviceId: deviceId, now: registeredAt));
      await _saveOfflineLicense(user.uid, expireAt, DateTime.now().toUtc());
      succeeded = true;
      return credential;
    } finally {
      await _finishAuthenticationSetup(
        pending,
        succeeded: succeeded,
        uid: credential?.user?.uid,
      );
    }
  }

  Future<UserCredential> login({
    required String email,
    required String password,
  }) async {
    final deviceId = await getActiveDeviceId();
    final pending = _startAuthenticationSetup();
    UserCredential? credential;
    var succeeded = false;
    try {
      credential = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw StateError('Firebase signed in without a user.');
      }

      final userDocument = _firestore.collection('users').doc(user.uid);
      final snapshot = await userDocument.get(
        const GetOptions(source: Source.server),
      );
      final data = snapshot.data();
      if (!snapshot.exists || data == null) {
        throw const LicenseAccessException(
          'Không tìm thấy hồ sơ bản quyền của tài khoản.',
        );
      }
      final rawExpireAt = data['expire_at'];
      if (rawExpireAt is! Timestamp) {
        throw const LicenseAccessException(
          'Thời hạn bản quyền trên máy chủ không hợp lệ.',
        );
      }

      final expireAt = rawExpireAt.toDate().toUtc();
      final lastOnlineAt = DateTime.now().toUtc();
      await _saveOfflineLicense(user.uid, expireAt, lastOnlineAt);
      await userDocument.update({'active_device_id': deviceId});
      succeeded = true;
      return credential;
    } finally {
      await _finishAuthenticationSetup(
        pending,
        succeeded: succeeded,
        uid: credential?.user?.uid,
      );
    }
  }

  Future<UserCredential> loginWithGoogle() async {
    final deviceId = await getActiveDeviceId();
    final pending = _startAuthenticationSetup();
    UserCredential? credential;
    var succeeded = false;
    try {
      final account = await GoogleAccountService.instance.signInAccount();
      if (account == null) {
        throw const LicenseAccessException('Đã hủy đăng nhập Google.');
      }
      final googleAuthentication = await account.authentication;
      final idToken = googleAuthentication.idToken;
      if (idToken == null || idToken.isEmpty) {
        throw const LicenseAccessException(
          'Google không cấp ID token. Hãy kiểm tra cấu hình OAuth của ứng dụng.',
        );
      }

      credential = await _auth.signInWithCredential(
        GoogleAuthProvider.credential(
          idToken: idToken,
          accessToken: googleAuthentication.accessToken,
        ),
      );
      final user = credential.user;
      if (user == null) {
        throw StateError('Firebase signed in without a user.');
      }

      final userDocument = _firestore.collection('users').doc(user.uid);
      final snapshot = await userDocument.get(
        const GetOptions(source: Source.server),
      );
      final now = DateTime.now().toUtc();
      final profile = snapshot.data();
      final DateTime expireAt;
      if (!snapshot.exists || profile == null) {
        expireAt = now.add(trialDuration);
        await userDocument.set(trialProfileData(deviceId: deviceId, now: now));
      } else {
        expireAt = _validateRemoteProfile(profile, now);
        await userDocument.update({'active_device_id': deviceId});
      }

      await _saveOfflineLicense(user.uid, expireAt, now);
      succeeded = true;
      return credential;
    } finally {
      await _finishAuthenticationSetup(
        pending,
        succeeded: succeeded,
        uid: credential?.user?.uid,
      );
    }
  }

  Future<void> sendPasswordResetEmail(String email) {
    final normalizedEmail = email.trim();
    if (normalizedEmail.isEmpty || !normalizedEmail.contains('@')) {
      throw ArgumentError.value(email, 'email', 'A valid email is required.');
    }
    return _auth.sendPasswordResetEmail(email: normalizedEmail);
  }

  static String renewalPaymentReference(String userId, {String? email}) {
    final normalizedEmail = email?.trim();
    if (normalizedEmail != null && normalizedEmail.isNotEmpty) {
      return normalizedEmail;
    }
    final identifier = userId.substring(0, min(8, userId.length)).toUpperCase();
    return 'GIAHAN$identifier';
  }

  static Uri vietQrPaymentUri(String userId, {String? email}) {
    return Uri.https(
      'img.vietqr.io',
      '/image/$_vietQrBankBin-$renewalAccountNumber-compact2.png',
      {
        'amount': '$renewalAmountVnd',
        'addInfo': renewalPaymentReference(userId, email: email),
        'accountName': renewalAccountName,
      },
    );
  }

  Future<void> waitForAuthenticationSetup() async {
    final pending = _pendingAuthenticationSetup;
    if (pending != null) await pending.future;
  }

  Future<void> validateAccess(String userId) async {
    final deviceId = await getActiveDeviceId();
    final userDocument = _firestore.collection('users').doc(userId);
    DocumentSnapshot<Map<String, dynamic>> snapshot;
    try {
      snapshot = await userDocument
          .get(const GetOptions(source: Source.server))
          .timeout(_serverReadTimeout);
    } on TimeoutException {
      await _validateOfflineAccess(userId);
      return;
    } on FirebaseException catch (error) {
      if (!_isNetworkUnavailable(error)) rethrow;
      await _validateOfflineAccess(userId);
      return;
    }

    final data = snapshot.data();
    if (!snapshot.exists || data == null) {
      await _clearOfflineLicense(userId);
      throw const LicenseAccessException(
        'Không tìm thấy hồ sơ bản quyền của tài khoản.',
      );
    }
    final DateTime expireAt;
    try {
      expireAt = _validateRemoteProfile(data, DateTime.now().toUtc());
    } on LicenseAccessException {
      await _clearOfflineLicense(userId);
      rethrow;
    }
    final activeDeviceId = data['active_device_id'];
    if (activeDeviceId != deviceId) {
      await _clearOfflineLicense(userId);
      if (_auth.currentUser?.uid == userId) await _auth.signOut();
      throw const LicenseAccessException(
        'Tài khoản đã được đăng nhập trên thiết bị khác. Đã đăng xuất.',
      );
    }

    await _saveOfflineLicense(userId, expireAt, DateTime.now().toUtc());
  }

  Future<String> getActiveDeviceId() async {
    if (!kIsWeb) {
      switch (defaultTargetPlatform) {
        case TargetPlatform.iOS:
          final identifier = (await _deviceInfo.iosInfo).identifierForVendor;
          if (identifier != null && identifier.isNotEmpty) {
            return 'ios:$identifier';
          }
        case TargetPlatform.macOS:
          final identifier = (await _deviceInfo.macOsInfo).systemGUID;
          if (identifier != null && identifier.isNotEmpty) {
            return 'macos:$identifier';
          }
        case TargetPlatform.windows:
          final identifier = (await _deviceInfo.windowsInfo).deviceId;
          if (identifier.isNotEmpty) return 'windows:$identifier';
        case TargetPlatform.linux:
          final identifier = (await _deviceInfo.linuxInfo).machineId;
          if (identifier != null && identifier.isNotEmpty) {
            return 'linux:$identifier';
          }
        case TargetPlatform.android:
        case TargetPlatform.fuchsia:
          break;
      }
    }

    return _getOrCreateInstallId();
  }

  Completer<void> _startAuthenticationSetup() {
    if (_pendingAuthenticationSetup != null) {
      throw StateError('An authentication setup is already in progress.');
    }
    final pending = Completer<void>();
    _pendingAuthenticationSetup = pending;
    return pending;
  }

  Future<void> _finishAuthenticationSetup(
    Completer<void> pending, {
    required bool succeeded,
    required String? uid,
  }) async {
    try {
      if (!succeeded && uid != null && _auth.currentUser?.uid == uid) {
        await _auth.signOut();
      }
    } finally {
      pending.complete();
      if (identical(_pendingAuthenticationSetup, pending)) {
        _pendingAuthenticationSetup = null;
      }
    }
  }

  static DateTime _validateRemoteProfile(
    Map<String, dynamic> profile,
    DateTime now,
  ) {
    if (profile['is_active'] != true) {
      throw const LicenseAccessException('Tài khoản đã bị vô hiệu hóa.');
    }

    final rawExpireAt = profile['expire_at'];
    if (rawExpireAt is! Timestamp) {
      throw const LicenseAccessException(
        'Thời hạn bản quyền trên máy chủ không hợp lệ.',
      );
    }
    final expireAt = rawExpireAt.toDate().toUtc();
    if (now.isAfter(expireAt)) {
      throw const LicenseExpiredException('Thời hạn sử dụng đã hết.');
    }
    return expireAt;
  }

  Future<void> _validateOfflineAccess(String userId) async {
    final preferences = await SharedPreferences.getInstance();
    final expireAtMs = preferences.getInt(_cacheKey(userId, 'expire_at'));
    final lastOnlineAtMs = preferences.getInt(
      _cacheKey(userId, 'last_online_at'),
    );
    if (expireAtMs == null || lastOnlineAtMs == null) {
      throw const LicenseAccessException(
        'Chưa có dữ liệu bản quyền lưu ngoại tuyến. Hãy kết nối mạng để xác thực.',
      );
    }

    final now = DateTime.now().toUtc();
    final expireAt = DateTime.fromMillisecondsSinceEpoch(
      expireAtMs,
      isUtc: true,
    );
    final lastOnlineAt = DateTime.fromMillisecondsSinceEpoch(
      lastOnlineAtMs,
      isUtc: true,
    );
    try {
      validateOfflineWindow(
        now: now,
        expireAt: expireAt,
        lastOnlineAt: lastOnlineAt,
      );
    } on LicenseAccessException {
      await _clearOfflineLicense(userId);
      rethrow;
    }
  }

  static void validateOfflineWindow({
    required DateTime now,
    required DateTime expireAt,
    required DateTime lastOnlineAt,
  }) {
    final currentTime = now.toUtc();
    final expiryTime = expireAt.toUtc();
    final lastVerifiedTime = lastOnlineAt.toUtc();
    if (currentTime.isAfter(expiryTime)) {
      throw const LicenseExpiredException('Thời hạn sử dụng đã hết.');
    }
    if (currentTime.isBefore(lastVerifiedTime)) {
      throw const LicenseAccessException(
        'Ngày trên thiết bị không hợp lệ. Hãy bật ngày giờ tự động.',
      );
    }
    if (currentTime.difference(lastVerifiedTime) > maxOfflinePeriod) {
      throw const LicenseAccessException(
        'Đã quá 7 ngày chưa xác thực trực tuyến. Hãy kết nối mạng để tiếp tục.',
      );
    }
  }

  Future<void> _saveOfflineLicense(
    String userId,
    DateTime expireAt,
    DateTime lastOnlineAt,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    final savedExpiry = await preferences.setInt(
      _cacheKey(userId, 'expire_at'),
      expireAt.toUtc().millisecondsSinceEpoch,
    );
    final savedLastOnline = await preferences.setInt(
      _cacheKey(userId, 'last_online_at'),
      lastOnlineAt.toUtc().millisecondsSinceEpoch,
    );
    if (!savedExpiry || !savedLastOnline) {
      await _clearOfflineLicense(userId);
      throw StateError('Could not save the offline license state.');
    }
  }

  Future<void> _clearOfflineLicense(String userId) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_cacheKey(userId, 'expire_at'));
    await preferences.remove(_cacheKey(userId, 'last_online_at'));
  }

  static String _cacheKey(String userId, String field) =>
      '$_licenseCachePrefix.${userId}_$field';

  static bool _isNetworkUnavailable(FirebaseException error) {
    return const {
      'unavailable',
      'deadline-exceeded',
      'network-request-failed',
    }.contains(error.code);
  }

  Future<String> _getOrCreateInstallId() async {
    final preferences = await SharedPreferences.getInstance();
    final savedId = preferences.getString(_deviceIdPreferenceKey);
    if (savedId != null && savedId.isNotEmpty) return savedId;

    final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final id =
        'install:${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
    if (!await preferences.setString(_deviceIdPreferenceKey, id)) {
      throw StateError('Could not persist the device identifier.');
    }
    return id;
  }
}
