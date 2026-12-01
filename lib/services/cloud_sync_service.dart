import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db_helper.dart';
import 'google_account_service.dart';

class CloudBackupEntry {
  const CloudBackupEntry({
    required this.id,
    required this.type,
    required this.createdAt,
    required this.summary,
  });

  final String id;
  final String type;
  final DateTime? createdAt;
  final Map<String, dynamic> summary;
}

class CloudBackupCatalog {
  const CloudBackupCatalog({required this.monthly, required this.recent});

  final List<CloudBackupEntry> monthly;
  final List<CloudBackupEntry> recent;
}

class CloudSyncService {
  CloudSyncService._();

  static final CloudSyncService instance = CloudSyncService._();
  static const _backupFormat = 'app_thu_cuoc_notebook_backup';
  static const _migrationKeyPrefix = 'drive_firestore_migration_completed_';

  DateTime? _lastDriveServerTime;

  CollectionReference<Map<String, dynamic>> _backups(String userId) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('backups');

  CollectionReference<Map<String, dynamic>> _legacyCustomers(String userId) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('sync_customers');

  CollectionReference<Map<String, dynamic>> _legacySyncState(String userId) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('sync_state');

  Map<String, dynamic> _emptySnapshot() => {
    'format': _backupFormat,
    'version': 5,
    'owner_uid': DbHelper.currentUserId,
    'exported_at': DateTime.now().toIso8601String(),
    'so_tay': <Map<String, dynamic>>[],
    'ky_cuoc': <Map<String, dynamic>>[],
    'gia_han': <Map<String, dynamic>>[],
    'nhom_ghi_chu': <Map<String, dynamic>>[],
    'ghi_chu': <Map<String, dynamic>>[],
  };

  Future<bool> hasPendingChanges() async {
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final rows = await database.rawQuery(
      'SELECT '
      '(SELECT COUNT(*) FROM khach_hang '
      'WHERE user_id = ? AND co_thay_doi = 1) + '
      '(SELECT COUNT(*) FROM so_tay_khach_hang '
      'WHERE user_id = ? AND co_thay_doi = 1) + '
      '(SELECT COUNT(*) FROM gia_han_khach_hang '
      'WHERE user_id = ? AND co_thay_doi = 1) + '
      '(SELECT COUNT(*) FROM nhom_ghi_chu '
      'WHERE user_id = ? AND co_thay_doi = 1) + '
      '(SELECT COUNT(*) FROM ghi_chu '
      'WHERE user_id = ? AND co_thay_doi = 1) AS cnt',
      [userId, userId, userId, userId, userId],
    );
    return (rows.first['cnt'] as int? ?? 0) > 0;
  }

  Future<bool> hasBackup(String userId) async {
    final api = await _driveApiForBackupCheck();
    if (api == null) return false;
    if (userId != DbHelper.currentUserId) {
      throw ArgumentError.value(userId, 'userId', 'Must be the active user.');
    }
    await _migrateLegacyFirestoreBackups(userId, api: api);
    final files = await _listDriveFiles(api);
    for (final file in files) {
      final name = file.name ?? '';
      if (name != 'latest.json' &&
          !name.startsWith('monthly_') &&
          !name.startsWith('recent_')) {
        continue;
      }
      try {
        await _readDriveFileSnapshot(api, file);
        return true;
      } on _DriveOwnershipException {
        continue;
      }
    }
    return false;
  }

  Future<MergePreview> previewSync() async {
    final userId = DbHelper.currentUserId;
    final api = await _authorizedDriveApi();
    await _migrateLegacyFirestoreBackups(userId, api: api);
    final localData = await DbHelper.readLocalSnapshot();
    _lastDriveServerTime = null;
    final driveData = await _readDriveSnapshot(api, 'latest');
    final serverTime = _lastDriveServerTime;
    final clockWarning =
        serverTime != null &&
            DateTime.now()
                    .toUtc()
                    .difference(serverTime.toUtc())
                    .inMilliseconds
                    .abs() >
                const Duration(minutes: 5).inMilliseconds
        ? 'Giờ thiết bị đang lệch hơn 5 phút so với Google Drive. '
              'Hãy bật đặt ngày giờ tự động trước khi đồng bộ để tránh '
              'dữ liệu cũ thắng khi đối chiếu.'
        : null;
    return DbHelper.mergeSnapshots(
      localData,
      driveData,
    ).withClockWarning(clockWarning);
  }

  Future<void> commitSync(
    Map<String, dynamic> mergedData, {
    bool createMonthlySnapshot = false,
    bool allowBillingCycleReplacement = false,
  }) async {
    final userId = DbHelper.currentUserId;
    final requestedOwner = mergedData['owner_uid'];
    if (requestedOwner != null && requestedOwner != userId) {
      throw Exception(
        'Bản sao lưu thuộc tài khoản Firebase khác. Không thể đồng bộ.',
      );
    }
    final api = await _authorizedDriveApi();
    await _migrateLegacyFirestoreBackups(userId, api: api);
    final localSnapshot = await DbHelper.readLocalSnapshot();
    final driveSnapshot = await _readDriveSnapshot(api, 'latest');
    final currentPreview = DbHelper.mergeSnapshots(
      localSnapshot,
      driveSnapshot,
    );
    if (currentPreview.hasBillingCycleMismatch) {
      if (!allowBillingCycleReplacement) {
        throw StateError(
          'Kỳ cước trên máy và Google Drive khác nhau. Hãy xác nhận rõ '
          'bộ dữ liệu cần dùng trước khi đồng bộ.',
        );
      }
      final selectedCycle = mergedData['billing_cycle'];
      final isKnownChoice =
          selectedCycle == localSnapshot['billing_cycle'] ||
          selectedCycle == driveSnapshot['billing_cycle'];
      if (!isKnownChoice) {
        throw StateError(
          'Không thể xác định bộ dữ liệu kỳ cước đã chọn để thay thế.',
        );
      }
    }
    final soTay =
        mergedData['so_tay'] as List<Map<String, dynamic>>? ?? const [];
    final kyCuoc =
        mergedData['ky_cuoc'] as List<Map<String, dynamic>>? ?? const [];
    final giaHan =
        mergedData['gia_han'] as List<Map<String, dynamic>>? ?? const [];
    final nhomGhiChu =
        mergedData['nhom_ghi_chu'] as List<Map<String, dynamic>>? ?? const [];
    final ghiChu =
        mergedData['ghi_chu'] as List<Map<String, dynamic>>? ?? const [];
    if (soTay.isEmpty &&
        kyCuoc.isEmpty &&
        giaHan.isEmpty &&
        nhomGhiChu.isEmpty &&
        ghiChu.isEmpty) {
      throw StateError('Không thể đồng bộ khi bản sao lưu không có dữ liệu.');
    }

    final normalized = DbHelper.parseNotebookBackup(
      DbHelper.encodeNotebookBackup(
        soTay,
        kyCuoc: kyCuoc,
        giaHan: giaHan,
        nhomGhiChu: nhomGhiChu,
        ghiChu: ghiChu,
        ownerUid: userId,
        billingCycle: mergedData['billing_cycle'] as String?,
      ),
    );
    await _upsertSnapshot(api, 'latest.json', normalized);

    final now = DateTime.now();
    if (createMonthlySnapshot) {
      final previousMonth = DateTime(
        now.year,
        now.month,
        1,
      ).subtract(const Duration(days: 1));
      final monthlyName =
          'monthly_${previousMonth.year}_${previousMonth.month.toString().padLeft(2, '0')}.json';
      await _upsertSnapshot(api, monthlyName, normalized);
    }

    final recentName = 'recent_${now.toUtc().microsecondsSinceEpoch}.json';
    await _upsertSnapshot(api, recentName, normalized);
    await DbHelper.applySnapshot(normalized, replace: true);
    await _trimRecentSnapshots(api);
  }

  Future<CloudBackupCatalog> listBackups() async {
    final api = await _authorizedDriveApi();
    await _migrateLegacyFirestoreBackups(DbHelper.currentUserId, api: api);
    final files = await _listDriveFiles(api);
    final monthly = <CloudBackupEntry>[];
    final recent = <CloudBackupEntry>[];
    for (final file in files) {
      final name = file.name;
      if (name == null || !name.endsWith('.json')) continue;
      final id = name.substring(0, name.length - '.json'.length);
      final isMonthly = RegExp(r'^monthly_\d{4}_\d{2}$').hasMatch(id);
      final isRecent = RegExp(r'^recent_\d+$').hasMatch(id);
      if (!isMonthly && !isRecent) continue;

      final properties = file.appProperties ?? const <String, String>{};
      try {
        await _readDriveFileSnapshot(api, file);
      } on _DriveOwnershipException {
        continue;
      }
      final entry = CloudBackupEntry(
        id: id,
        type: isMonthly ? 'monthly' : 'recent',
        createdAt: _backupDate(id, file.modifiedTime),
        summary: {
          'so_tay_count': int.tryParse(properties['so_tay_count'] ?? '') ?? 0,
          'pending_count': int.tryParse(properties['pending_count'] ?? '') ?? 0,
        },
      );
      (isMonthly ? monthly : recent).add(entry);
    }
    monthly.sort((a, b) => b.id.compareTo(a.id));
    recent.sort(
      (a, b) => (b.createdAt?.millisecondsSinceEpoch ?? 0).compareTo(
        a.createdAt?.millisecondsSinceEpoch ?? 0,
      ),
    );
    return CloudBackupCatalog(monthly: monthly, recent: recent);
  }

  Future<void> restoreBackup(String backupId, {required bool merge}) async {
    final api = await _authorizedDriveApi();
    await _migrateLegacyFirestoreBackups(DbHelper.currentUserId, api: api);
    final backup = await _readDriveSnapshot(api, backupId);
    Map<String, dynamic> result;
    if (merge) {
      final preview = DbHelper.mergeSnapshots(
        await DbHelper.readLocalSnapshot(),
        backup,
      );
      if (preview.hasBillingCycleMismatch) {
        throw Exception(
          'Kỳ cước trên máy và bản sao lưu khác nhau. Hãy chọn thay toàn bộ '
          'bằng bản sao lưu hoặc dùng màn hình Đồng bộ để chọn dữ liệu chuẩn.',
        );
      }
      result = preview.mergedData;
    } else {
      result = backup;
    }

    if (!merge) {
      await DbHelper.saveLocalSnapshotBackup(
        await DbHelper.readLocalSnapshot(),
      );
    }
    await DbHelper.applySnapshot(result, replace: true);
  }

  Future<drive.DriveApi> _authorizedDriveApi() async {
    var account = await GoogleAccountService.instance.signInSilently();
    account ??= await GoogleAccountService.instance.signInAccount();
    if (account == null) {
      throw StateError('Đã hủy đăng nhập Google Drive.');
    }
    return _driveApiForAccount(account);
  }

  Future<drive.DriveApi?> _driveApiForBackupCheck() async {
    var account = await GoogleAccountService.instance.signInSilently();
    account ??= await GoogleAccountService.instance.signInAccount();
    if (account == null) return null;
    return _driveApiForAccount(account);
  }

  Future<drive.DriveApi> _driveApiForAccount(
    GoogleSignInAccount account,
  ) async {
    final authentication = await account.authentication;
    final accessToken = authentication.accessToken;
    if (accessToken == null || accessToken.isEmpty) {
      throw StateError('Google không cấp access token cho Google Drive.');
    }
    return drive.DriveApi(
      _GoogleAuthClient(
        accessToken,
        onServerDate: (date) => _lastDriveServerTime = date,
      ),
    );
  }

  Future<Map<String, dynamic>> _readDriveSnapshot(
    drive.DriveApi api,
    String backupId,
  ) async {
    final name = backupId == 'latest' ? 'latest.json' : '$backupId.json';
    final file = (await _listDriveFiles(api)).where((item) {
      return item.name == name;
    }).toList();
    if (file.isEmpty) {
      if (backupId == 'latest') return _emptySnapshot();
      throw StateError(
        'Không tìm thấy bản sao lưu "$backupId" trên Google Drive.',
      );
    }
    final snapshots = <Map<String, dynamic>>[];
    for (final entry in file) {
      snapshots.add(await _readDriveFileSnapshot(api, entry));
    }
    return snapshots.first;
  }

  Future<Map<String, dynamic>> _readDriveFileSnapshot(
    drive.DriveApi api,
    drive.File file,
  ) async {
    final fileId = file.id;
    if (fileId == null) {
      throw StateError('Bản sao lưu Google Drive không có ID hợp lệ.');
    }
    final downloaded = await api.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
    );
    if (downloaded is! drive.Media) {
      throw StateError(
        'Google Drive không trả về nội dung JSON của bản sao lưu.',
      );
    }
    final contents = await downloaded.stream.transform(utf8.decoder).join();
    final snapshot = DbHelper.parseNotebookBackup(contents);
    _assertDriveFileOwner(file, snapshot['owner_uid']);
    return snapshot;
  }

  void _assertDriveFileOwner(drive.File file, Object? snapshotOwner) {
    final currentUid = DbHelper.currentUserId;
    final metadataOwner = file.appProperties?['owner_uid'];
    if ((metadataOwner != null && metadataOwner != currentUid) ||
        (snapshotOwner != null && snapshotOwner != currentUid)) {
      throw _DriveOwnershipException(
        'Bản sao lưu trên Google Drive thuộc tài khoản Firebase khác. '
        'Hãy đăng nhập đúng tài khoản trước khi xem hoặc đồng bộ dữ liệu.',
      );
    }
    if (metadataOwner == null && snapshotOwner == null) {
      throw _DriveOwnershipException(
        'Không xác định được chủ sở hữu bản sao lưu trên Google Drive. '
        'Để bảo vệ dữ liệu, ứng dụng không thể đồng bộ file cũ này.',
      );
    }
  }

  Future<List<drive.File>> _listDriveFiles(drive.DriveApi api) async {
    final files = <drive.File>[];
    String? pageToken;
    do {
      final page = await api.files.list(
        spaces: 'appDataFolder',
        q: 'trashed = false',
        pageSize: 1000,
        pageToken: pageToken,
        orderBy: 'modifiedTime desc',
        $fields:
            'files(id,name,mimeType,modifiedTime,appProperties),nextPageToken',
      );
      files.addAll(page.files ?? const <drive.File>[]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return files;
  }

  Future<void> _upsertSnapshot(
    drive.DriveApi api,
    String name,
    Map<String, dynamic> snapshot,
  ) async {
    final snapshotOwner = snapshot['owner_uid'];
    if (snapshotOwner != null && snapshotOwner != DbHelper.currentUserId) {
      throw Exception(
        'Bản sao lưu thuộc tài khoản Firebase khác. Không thể ghi lên Drive.',
      );
    }
    final normalized = DbHelper.parseNotebookBackup(
      DbHelper.encodeNotebookBackup(
        snapshot['so_tay'] as List<Map<String, dynamic>>,
        kyCuoc: snapshot['ky_cuoc'] as List<Map<String, dynamic>>,
        giaHan: snapshot['gia_han'] as List<Map<String, dynamic>>,
        nhomGhiChu:
            snapshot['nhom_ghi_chu'] as List<Map<String, dynamic>>,
        ghiChu: snapshot['ghi_chu'] as List<Map<String, dynamic>>,
        ownerUid: DbHelper.currentUserId,
        billingCycle: snapshot['billing_cycle'] as String?,
      ),
    );
    final contents = DbHelper.encodeNotebookBackup(
      normalized['so_tay'] as List<Map<String, dynamic>>,
      kyCuoc: normalized['ky_cuoc'] as List<Map<String, dynamic>>,
      giaHan: normalized['gia_han'] as List<Map<String, dynamic>>,
      nhomGhiChu:
          normalized['nhom_ghi_chu'] as List<Map<String, dynamic>>,
      ghiChu: normalized['ghi_chu'] as List<Map<String, dynamic>>,
      ownerUid: DbHelper.currentUserId,
      billingCycle: normalized['billing_cycle'] as String?,
    );
    final pendingCount = (normalized['ky_cuoc'] as List<Map<String, dynamic>>)
        .where((row) {
          final status = (row['trang_thai'] as num?)?.toInt() ?? 0;
          return status == 1 || status == 3;
        })
        .length;
    final metadata = drive.File(
      name: name,
      mimeType: 'application/json',
      appProperties: {
        'owner_uid': DbHelper.currentUserId,
        'so_tay_count': '${(normalized['so_tay'] as List).length}',
        'pending_count': '$pendingCount',
        'gia_han_count':
            '${(normalized['gia_han'] as List<Map<String, dynamic>>).where((row) => row['is_deleted'] != 1).length}',
      },
    );
    final bytes = utf8.encode(contents);
    final media = drive.Media(
      Stream<List<int>>.value(bytes),
      bytes.length,
      contentType: 'application/json',
    );
    final matches = (await _listDriveFiles(
      api,
    )).where((file) => file.name == name && file.id != null).toList();
    for (final match in matches) {
      await _readDriveFileSnapshot(api, match);
    }
    if (matches.isEmpty) {
      await api.files.create(
        drive.File(
          name: name,
          mimeType: 'application/json',
          parents: ['appDataFolder'],
          appProperties: metadata.appProperties,
        ),
        uploadMedia: media,
      );
      return;
    }

    await api.files.update(metadata, matches.first.id!, uploadMedia: media);
    for (final duplicate in matches.skip(1)) {
      await api.files.delete(duplicate.id!);
    }
  }

  Future<void> _trimRecentSnapshots(drive.DriveApi api) async {
    final recent =
        (await _listDriveFiles(api))
            .where(
              (file) =>
                  file.name?.startsWith('recent_') == true && file.id != null,
            )
            .where(
              (file) =>
                  file.appProperties?['owner_uid'] == DbHelper.currentUserId,
            )
            .toList()
          ..sort((a, b) => (b.name ?? '').compareTo(a.name ?? ''));
    for (final expired in recent.skip(5)) {
      await _readDriveFileSnapshot(api, expired);
      await api.files.delete(expired.id!);
    }
  }

  Future<void> _migrateLegacyFirestoreBackups(
    String userId, {
    drive.DriveApi? api,
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final migrationKey = '$_migrationKeyPrefix$userId';
    if (preferences.getBool(migrationKey) == true) return;

    final userProfile = FirebaseFirestore.instance
        .collection('users')
        .doc(userId);
    final profileSnapshot = await userProfile.get(
      const GetOptions(source: Source.server),
    );
    final profile = profileSnapshot.data();
    if (!profileSnapshot.exists || profile == null) {
      throw StateError('Không tìm thấy hồ sơ bản quyền khi di trú dữ liệu.');
    }
    if (!profile.containsKey('ho_ten') && !profile.containsKey('email')) {
      await preferences.setBool(migrationKey, true);
      return;
    }

    final legacyBackups = await _backups(
      userId,
    ).get(const GetOptions(source: Source.server));
    final legacyCustomers = await _legacyCustomers(
      userId,
    ).get(const GetOptions(source: Source.server));
    final legacySyncState = await _legacySyncState(
      userId,
    ).get(const GetOptions(source: Source.server));
    if (legacyBackups.docs.isEmpty &&
        legacyCustomers.docs.isEmpty &&
        legacySyncState.docs.isEmpty) {
      await userProfile.update({
        'ho_ten': FieldValue.delete(),
        'email': FieldValue.delete(),
      });
      await preferences.setBool(migrationKey, true);
      return;
    }

    final driveApi = api ?? await _authorizedDriveApi();
    final legacySnapshots =
        <({String id, String name, Map<String, dynamic> data})>[];
    var fallbackIndex = 0;
    for (final document in legacyBackups.docs) {
      final data = document.data();
      final contents = data['contents'];
      if (contents is! String) {
        throw StateError(
          'Bản sao lưu Firestore "${document.id}" không có nội dung JSON; '
          'dữ liệu cũ chưa được xóa.',
        );
      }
      final snapshot = DbHelper.parseNotebookBackup(contents);
      final name = _legacyBackupName(document.id, data, fallbackIndex++);
      legacySnapshots.add((id: document.id, name: name, data: snapshot));
    }

    Map<String, dynamic>? customerSnapshot;
    if (legacyCustomers.docs.isNotEmpty) {
      final customers = legacyCustomers.docs.map((document) {
        final row = document.data();
        return {
          'ma_tb': row['ma_tb'] ?? document.id,
          'ho_ten': row['ho_ten'] ?? '',
          'dia_chi': row['dia_chi'] ?? '',
          'sdt': row['sdt'] ?? '',
          'dich_vu': row['dich_vu'] ?? '',
          'to_thu_goc': row['to_thu_goc'] ?? '',
          'khu_vuc': row['khu_vuc'] ?? '',
          'hinh_thuc': row['hinh_thuc'] ?? '',
          'ghi_chu': row['ghi_chu'] ?? '',
          'lat': row['latitude'],
          'lng': row['longitude'],
          'updated_at': _timestampString(row['updated_at']),
        };
      }).toList();
      customerSnapshot = DbHelper.parseNotebookBackup(
        jsonEncode({
          'format': _backupFormat,
          'version': 3,
          'exported_at': DateTime.now().toIso8601String(),
          'so_tay': customers,
          'ky_cuoc': <Map<String, dynamic>>[],
        }),
      );
    }

    Map<String, dynamic>? latestSnapshot;
    final latestLegacy = legacySnapshots.where((entry) {
      return entry.id == 'latest' || entry.name == 'latest.json';
    }).firstOrNull;
    final notebookLegacy = legacySnapshots.where((entry) {
      return entry.id == 'notebook';
    }).firstOrNull;
    final selectedLegacy =
        latestLegacy ??
        notebookLegacy ??
        (legacySnapshots.isEmpty ? null : legacySnapshots.last);
    if (selectedLegacy != null) latestSnapshot = selectedLegacy.data;
    if (customerSnapshot != null) {
      latestSnapshot = latestSnapshot == null
          ? customerSnapshot
          : DbHelper.mergeSnapshots(
              latestSnapshot,
              customerSnapshot,
            ).mergedData;
    }

    final existingLatest = (await _listDriveFiles(driveApi))
        .where((file) => file.name == 'latest.json' && file.id != null)
        .firstOrNull;
    if (existingLatest != null) {
      final existing = await _readDriveSnapshot(driveApi, 'latest');
      latestSnapshot = latestSnapshot == null
          ? existing
          : DbHelper.mergeSnapshots(existing, latestSnapshot).mergedData;
    }

    for (final legacy in legacySnapshots) {
      if (legacy.name != 'latest.json') {
        await _upsertSnapshot(driveApi, legacy.name, legacy.data);
      }
    }
    if (latestSnapshot != null) {
      await _upsertSnapshot(driveApi, 'latest.json', latestSnapshot);
      final uploaded = await _readDriveSnapshot(driveApi, 'latest');
      DbHelper.parseNotebookBackup(
        DbHelper.encodeNotebookBackup(
          uploaded['so_tay'] as List<Map<String, dynamic>>,
          kyCuoc: uploaded['ky_cuoc'] as List<Map<String, dynamic>>,
          giaHan: uploaded['gia_han'] as List<Map<String, dynamic>>,
          nhomGhiChu:
              uploaded['nhom_ghi_chu'] as List<Map<String, dynamic>>,
          ghiChu: uploaded['ghi_chu'] as List<Map<String, dynamic>>,
          ownerUid: uploaded['owner_uid'] as String?,
          billingCycle: uploaded['billing_cycle'] as String?,
        ),
      );
    }

    await _deleteLegacyDocuments(
      legacyBackups.docs.map((doc) => doc.reference),
    );
    await _deleteLegacyDocuments(
      legacyCustomers.docs.map((doc) => doc.reference),
    );
    await _deleteLegacyDocuments(
      legacySyncState.docs.map((doc) => doc.reference),
    );
    await userProfile.update({
      'ho_ten': FieldValue.delete(),
      'email': FieldValue.delete(),
    });
    await preferences.setBool(migrationKey, true);
  }

  String _legacyBackupName(
    String id,
    Map<String, dynamic> data,
    int fallbackIndex,
  ) {
    if (id == 'latest' || id == 'notebook') return 'latest.json';
    if (RegExp(r'^monthly_\d{4}_\d{2}$').hasMatch(id)) return '$id.json';
    if (RegExp(r'^recent_\d+$').hasMatch(id)) return '$id.json';
    final type = data['type'];
    if (type == 'monthly') {
      final date = _timestamp(data['created_at'] ?? data['updated_at']);
      if (date != null) {
        return 'monthly_${date.year}_${date.month.toString().padLeft(2, '0')}.json';
      }
    }
    final date = _timestamp(data['created_at'] ?? data['updated_at']);
    final microseconds =
        date?.toUtc().microsecondsSinceEpoch ??
        DateTime.now().toUtc().microsecondsSinceEpoch + fallbackIndex;
    return 'recent_$microseconds.json';
  }

  DateTime? _backupDate(String id, DateTime? modifiedTime) {
    final monthlyMatch = RegExp(r'^monthly_(\d{4})_(\d{2})$').firstMatch(id);
    if (monthlyMatch != null) {
      return DateTime(
        int.parse(monthlyMatch.group(1)!),
        int.parse(monthlyMatch.group(2)!),
      );
    }
    final recentMatch = RegExp(r'^recent_(\d+)$').firstMatch(id);
    if (recentMatch != null) {
      return DateTime.fromMicrosecondsSinceEpoch(
        int.parse(recentMatch.group(1)!),
        isUtc: true,
      );
    }
    return modifiedTime;
  }

  DateTime? _timestamp(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  String? _timestampString(Object? value) =>
      _timestamp(value)?.toIso8601String();

  Future<void> _deleteLegacyDocuments(
    Iterable<DocumentReference<Map<String, dynamic>>> references,
  ) async {
    final documents = references.toList();
    for (var start = 0; start < documents.length; start += 400) {
      final batch = FirebaseFirestore.instance.batch();
      for (final document in documents.skip(start).take(400)) {
        batch.delete(document);
      }
      await batch.commit();
    }
  }
}

class _GoogleAuthClient extends http.BaseClient {
  _GoogleAuthClient(this._accessToken, {required this.onServerDate})
    : _inner = http.Client();

  final String _accessToken;
  final void Function(DateTime) onServerDate;
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    request.headers['Authorization'] = 'Bearer $_accessToken';
    final response = await _inner.send(request);
    final dateHeader = response.headers['date'];
    if (dateHeader != null) {
      try {
        onServerDate(
          DateFormat(
            "EEE, dd MMM yyyy HH:mm:ss 'GMT'",
            'en_US',
          ).parseUtc(dateHeader),
        );
      } on FormatException {
        // Ignore malformed server date headers; the Drive request itself succeeded.
      }
    }
    return response;
  }

  @override
  void close() {
    _inner.close();
  }
}

class _DriveOwnershipException extends StateError {
  _DriveOwnershipException(super.message);
}
