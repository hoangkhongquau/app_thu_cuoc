import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'db_helper.dart';

class CloudSyncSnapshot {
  const CloudSyncSnapshot({
    required this.localCustomerCount,
    required this.localUpdatedAt,
    required this.cloudCustomerCount,
    required this.cloudUpdatedAt,
    required this.hasPendingChanges,
  });

  final int localCustomerCount;
  final DateTime? localUpdatedAt;
  final int cloudCustomerCount;
  final DateTime? cloudUpdatedAt;
  final bool hasPendingChanges;
}

class CloudSyncService {
  CloudSyncService._();

  static final CloudSyncService instance = CloudSyncService._();
  static const _localUpdatedAtPrefix = 'cloud_sync_local_updated_at_';

  CollectionReference<Map<String, dynamic>> _customers(String userId) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('sync_customers');

  DocumentReference<Map<String, dynamic>> _syncState(String userId) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('sync_state')
          .doc('current');

  DocumentReference<Map<String, dynamic>> _legacyBackup(String userId) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('backups')
          .doc('notebook');

  Future<void> markLocalChanged() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      '$_localUpdatedAtPrefix${DbHelper.currentUserId}',
      DateTime.now().toUtc().toIso8601String(),
    );
  }

  Future<bool> hasPendingChanges() async {
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final rows = await database.rawQuery(
      'SELECT '
      '(SELECT COUNT(*) FROM khach_hang '
      'WHERE user_id = ? AND co_thay_doi = 1) + '
      '(SELECT COUNT(*) FROM so_tay_khach_hang '
      'WHERE user_id = ? AND co_thay_doi = 1) AS cnt',
      [userId, userId],
    );
    return (Sqflite.firstIntValue(rows) ?? 0) > 0;
  }

  Future<CloudSyncSnapshot> getSnapshot() async {
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final records = await _readLocalCustomers(database, userId);
    final pendingChanges = await hasPendingChanges();
    final preferences = await SharedPreferences.getInstance();
    final localTimestamp = preferences.getString(
      '$_localUpdatedAtPrefix$userId',
    );
    final cloudState = await _syncState(
      userId,
    ).get(const GetOptions(source: Source.server));
    final cloudData = cloudState.data();
    final cloudTimestamp = cloudData?['updated_at'];
    var cloudCount = (cloudData?['customer_count'] as num?)?.toInt();
    DateTime? cloudUpdatedAt = cloudTimestamp is Timestamp
        ? cloudTimestamp.toDate().toLocal()
        : null;
    if (cloudCount == null) {
      final legacyBackup = await _legacyBackup(
        userId,
      ).get(const GetOptions(source: Source.server));
      final legacyData = legacyBackup.data();
      final contents = legacyData?['contents'];
      if (contents is String) {
        cloudCount = DbHelper.parseNotebookBackup(contents).length;
      } else {
        final cloudCustomers = await _customers(
          userId,
        ).get(const GetOptions(source: Source.server));
        cloudCount = cloudCustomers.docs.length;
      }
      final legacyTimestamp = legacyData?['updated_at'];
      if (cloudUpdatedAt == null && legacyTimestamp is Timestamp) {
        cloudUpdatedAt = legacyTimestamp.toDate().toLocal();
      }
    }

    return CloudSyncSnapshot(
      localCustomerCount: records.length,
      localUpdatedAt: localTimestamp == null
          ? null
          : DateTime.tryParse(localTimestamp)?.toLocal(),
      cloudCustomerCount: cloudCount,
      cloudUpdatedAt: cloudUpdatedAt,
      hasPendingChanges: pendingChanges,
    );
  }

  Future<void> upload() async {
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final records = await _readLocalCustomers(database, userId);
    if (records.isEmpty) {
      throw StateError('Không thể đẩy lên mây khi máy không có khách hàng.');
    }

    final customerCollection = _customers(userId);
    final encodedRecords = <String, Map<String, dynamic>>{
      for (final record in records)
        _encodeAccount(record['ma_tb'].toString()): record,
    };
    for (final chunk in _chunks(encodedRecords.entries.toList(), 400)) {
      final batch = FirebaseFirestore.instance.batch();
      for (final entry in chunk) {
        batch.set(customerCollection.doc(entry.key), entry.value);
      }
      await batch.commit();
    }

    final remoteRecords = await customerCollection.get(
      const GetOptions(source: Source.server),
    );

    await _syncState(userId).set({
      'customer_count': remoteRecords.docs.length,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await database.transaction((transaction) async {
      for (final accountChunk in _chunks(
        records.map((record) => record['ma_tb'].toString()).toList(),
        400,
      )) {
        final placeholders = List.filled(accountChunk.length, '?').join(',');
        await transaction.rawUpdate(
          'UPDATE khach_hang SET co_thay_doi = 0 '
          'WHERE user_id = ? AND ma_tb IN ($placeholders)',
          [userId, ...accountChunk],
        );
        await transaction.rawUpdate(
          'UPDATE so_tay_khach_hang SET co_thay_doi = 0 '
          'WHERE user_id = ? AND ma_tb IN ($placeholders)',
          [userId, ...accountChunk],
        );
      }
    });
  }

  Future<void> download({required bool merge}) async {
    final userId = DbHelper.currentUserId;
    final snapshot = await _customers(
      userId,
    ).get(const GetOptions(source: Source.server));
    var records = snapshot.docs
        .map((document) => Map<String, dynamic>.from(document.data()))
        .toList();
    if (records.isEmpty) {
      final backup = await _legacyBackup(
        userId,
      ).get(const GetOptions(source: Source.server));
      final contents = backup.data()?['contents'];
      if (contents is String) {
        records = DbHelper.parseNotebookBackup(contents);
      }
    }
    await DbHelper.applySyncedNotebookRecords(records, merge: merge);
    await markLocalChanged();
  }

  Future<List<Map<String, dynamic>>> _readLocalCustomers(
    Database database,
    String userId,
  ) async {
    final currentRows = await database.query(
      'khach_hang',
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    final notebookRows = await database.query(
      'so_tay_khach_hang',
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    final records = <String, Map<String, dynamic>>{
      for (final row in currentRows)
        row['ma_tb'].toString(): Map<String, dynamic>.from(row),
    };
    for (final row in notebookRows) {
      final account = row['ma_tb'].toString();
      records[account] = {
        ...?records[account],
        ...Map<String, dynamic>.from(row),
      };
    }
    return records.values.map((record) {
      return {
        'ma_tb': record['ma_tb'],
        'ho_ten': record['ho_ten'] ?? '',
        'dia_chi': record['dia_chi'] ?? '',
        'sdt': record['sdt'] ?? '',
        'dich_vu': record['dich_vu'] ?? '',
        'to_thu_goc': record['to_thu_goc'] ?? '',
        'khu_vuc': record['khu_vuc'] ?? '',
        'hinh_thuc': record['hinh_thuc'] ?? '',
        'ghi_chu': record['ghi_chu'] ?? '',
        'latitude': record['latitude'],
        'longitude': record['longitude'],
      };
    }).toList();
  }

  String _encodeAccount(String account) =>
      base64Url.encode(utf8.encode(account)).replaceAll('=', '');

  List<List<T>> _chunks<T>(List<T> values, int size) => [
    for (var start = 0; start < values.length; start += size)
      values.sublist(
        start,
        start + size > values.length ? values.length : start + size,
      ),
  ];
}
