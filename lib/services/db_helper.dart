import 'dart:convert';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'search_normalizer.dart';

enum ImportFileMode { beginningBalance, arrears, notebookOnly }

class ImportResult {
  const ImportResult({
    required this.processedCount,
    required this.missingFrequentCustomers,
    this.importedAccounts = const {},
  });

  final int processedCount;
  final List<Map<String, dynamic>> missingFrequentCustomers;
  final Set<String> importedAccounts;
}

class ImportPreview {
  const ImportPreview({
    required this.totalAccounts,
    required this.newAccounts,
    required this.hiddenAccounts,
  });

  final int totalAccounts;
  final int newAccounts;
  final int hiddenAccounts;
}

class MergePreview {
  const MergePreview({
    required this.mergedData,
    required this.addedCount,
    required this.changedList,
    required this.preservedPendingCount,
    required this.localCustomerCount,
    required this.cloudCustomerCount,
    required this.localRenewalCount,
    required this.cloudRenewalCount,
    this.localSnapshot,
    this.cloudSnapshot,
    this.hasBillingCycleMismatch = false,
    this.clockWarning,
  });

  final Map<String, dynamic> mergedData;
  final int addedCount;
  final List<Map<String, dynamic>> changedList;
  final int preservedPendingCount;
  final int localCustomerCount;
  final int cloudCustomerCount;
  final int localRenewalCount;
  final int cloudRenewalCount;
  final Map<String, dynamic>? localSnapshot;
  final Map<String, dynamic>? cloudSnapshot;
  final bool hasBillingCycleMismatch;
  final String? clockWarning;

  MergePreview withClockWarning(String? warning) => MergePreview(
    mergedData: mergedData,
    addedCount: addedCount,
    changedList: changedList,
    preservedPendingCount: preservedPendingCount,
    localCustomerCount: localCustomerCount,
    cloudCustomerCount: cloudCustomerCount,
    localRenewalCount: localRenewalCount,
    cloudRenewalCount: cloudRenewalCount,
    localSnapshot: localSnapshot,
    cloudSnapshot: cloudSnapshot,
    hasBillingCycleMismatch: hasBillingCycleMismatch,
    clockWarning: warning,
  );
}

class DbHelper {
  static const String _legacyUserId = '__legacy__';
  static Database? _db;
  static String? _currentUserId;

  static String get currentUserId {
    final userId = _currentUserId;
    if (userId == null) {
      throw StateError('A signed-in user is required to access customer data.');
    }
    return userId;
  }

  static void setCurrentUserId(String userId) {
    final normalizedUserId = userId.trim();
    if (normalizedUserId.isEmpty || normalizedUserId == _legacyUserId) {
      throw ArgumentError.value(userId, 'userId', 'Must be a valid user ID.');
    }
    _currentUserId = normalizedUserId;
  }

  static void clearCurrentUserId() {
    _currentUserId = null;
  }

  static Future<bool> hasLocalCustomerData([String? userId]) async {
    final normalizedUserId = (userId ?? _currentUserId)?.trim();
    if (normalizedUserId == null || normalizedUserId.isEmpty) return false;
    final database = await db;
    final counts = await database.rawQuery(
      'SELECT '
      '(SELECT COUNT(*) FROM khach_hang WHERE user_id = ?) + '
      '(SELECT COUNT(*) FROM so_tay_khach_hang WHERE user_id = ?) + '
      '(SELECT COUNT(*) FROM gia_han_khach_hang '
      'WHERE user_id = ? AND is_deleted = 0) + '
      '(SELECT COUNT(*) FROM nhom_ghi_chu WHERE user_id = ?) + '
      '(SELECT COUNT(*) FROM ghi_chu '
      'WHERE user_id = ? AND is_deleted = 0) AS cnt',
      [
        normalizedUserId,
        normalizedUserId,
        normalizedUserId,
        normalizedUserId,
        normalizedUserId,
      ],
    );
    return Sqflite.firstIntValue(counts) != 0;
  }

  static Future<void> assignQuickMethod({
    required String account,
    required String method,
  }) async {
    final userId = currentUserId;
    final database = await db;
    final updatedAt = DateTime.now().toIso8601String();
    await database.transaction((transaction) async {
      await transaction.update(
        'khach_hang',
        {'hinh_thuc': method, 'co_thay_doi': 1},
        where: 'user_id = ? AND ma_tb = ?',
        whereArgs: [userId, account],
      );

      final current = await transaction.query(
        'khach_hang',
        where: 'user_id = ? AND ma_tb = ?',
        whereArgs: [userId, account],
      );
      if (current.isEmpty) return;
      final row = Map<String, Object?>.from(current.single);
      final existingNotebook = await transaction.query(
        'so_tay_khach_hang',
        where: 'user_id = ? AND ma_tb = ?',
        whereArgs: [userId, account],
      );
      final notebook = existingNotebook.isEmpty
          ? null
          : Map<String, Object?>.from(existingNotebook.single);
      await transaction.insert('so_tay_khach_hang', {
        'user_id': userId,
        'ma_tb': account,
        'ho_ten': row['ho_ten'],
        'dia_chi': row['dia_chi'],
        'sdt': row['sdt'],
        'dich_vu': row['dich_vu'],
        'to_thu_goc': row['to_thu_goc'],
        'khu_vuc': row['khu_vuc'],
        'hinh_thuc': method,
        'ghi_chu': notebook?['ghi_chu'] ?? row['ghi_chu'],
        'latitude': notebook?['latitude'],
        'longitude': notebook?['longitude'],
        'co_thay_doi': 1,
        'updated_at': updatedAt,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  static DateTime addRenewalMonths(DateTime startDate, int months) {
    if (months <= 0) {
      throw ArgumentError.value(months, 'months', 'Must be greater than 0.');
    }
    final monthIndex = startDate.year * 12 + startDate.month - 1 + months;
    final targetYear = monthIndex ~/ 12;
    final targetMonth = monthIndex % 12 + 1;
    final lastDay = DateTime(targetYear, targetMonth + 1, 0).day;
    return DateTime(targetYear, targetMonth, min(startDate.day, lastDay));
  }

  static int? renewalDaysLeft(String expiryDate, {DateTime? today}) {
    final expiry = DateTime.tryParse(expiryDate);
    if (expiry == null) return null;
    final expiryDay = DateTime(expiry.year, expiry.month, expiry.day);
    final current = today ?? DateTime.now();
    final currentDay = DateTime(current.year, current.month, current.day);
    return expiryDay.difference(currentDay).inDays;
  }

  static Future<List<Map<String, dynamic>>> getRenewals() async {
    final database = await db;
    return database.query(
      'gia_han_khach_hang',
      where: 'user_id = ? AND is_deleted = 0',
      whereArgs: [currentUserId],
      orderBy: 'ngay_het_han ASC, ho_ten COLLATE NOCASE ASC',
    );
  }

  static Future<void> saveRenewal({
    String? id,
    required String account,
    required String name,
    required DateTime renewalDate,
    required int months,
    String phone = '',
    String address = '',
    String note = '',
  }) async {
    final normalizedAccount = account.trim();
    final normalizedName = name.trim();
    if (normalizedAccount.isEmpty || normalizedName.isEmpty || months <= 0) {
      throw ArgumentError('Tên, mã Account và số tháng lớn hơn 0 là bắt buộc.');
    }
    final userId = currentUserId;
    final database = await db;
    final now = DateTime.now();
    final renewalDay = DateTime(
      renewalDate.year,
      renewalDate.month,
      renewalDate.day,
    );
    final expiryDay = addRenewalMonths(renewalDay, months);
    final normalizedId = id?.trim();
    final renewalId = normalizedId?.isNotEmpty == true
        ? normalizedId!
        : '${now.toUtc().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    if (normalizedId?.isNotEmpty == true) {
      final existing = await database.query(
        'gia_han_khach_hang',
        columns: ['id'],
        where: 'id = ? AND user_id = ?',
        whereArgs: [renewalId, userId],
        limit: 1,
      );
      if (existing.isEmpty) {
        throw StateError('Không tìm thấy khách hàng gia hạn cần cập nhật.');
      }
    }
    await database.insert('gia_han_khach_hang', {
      'id': renewalId,
      'user_id': userId,
      'ma_tb': normalizedAccount,
      'ho_ten': normalizedName,
      'sdt': phone.trim(),
      'dia_chi': address.trim(),
      'ngay_gia_han': _formatDateOnly(renewalDay),
      'so_thang': months,
      'ngay_het_han': _formatDateOnly(expiryDay),
      'ghi_chu': note.trim(),
      'updated_at': now.toIso8601String(),
      'co_thay_doi': 1,
      'is_deleted': 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> deleteRenewal(String id) async {
    final userId = currentUserId;
    final database = await db;
    final updatedAt = DateTime.now().toIso8601String();
    final updatedCount = await database.update(
      'gia_han_khach_hang',
      {'is_deleted': 1, 'co_thay_doi': 1, 'updated_at': updatedAt},
      where: 'id = ? AND user_id = ? AND is_deleted = 0',
      whereArgs: [id, userId],
    );
    if (updatedCount == 0) {
      throw StateError('Không tìm thấy khách hàng gia hạn cần xóa.');
    }
  }

  static String _formatDateOnly(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static Future<Database> get db async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    _db = await openDatabase(
      p.join(dbPath, 'thu_cuoc_lang_co.db'),
      version: 10,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE so_tay_khach_hang (
            user_id TEXT NOT NULL,
            ma_tb TEXT NOT NULL,
            ho_ten TEXT,
            dia_chi TEXT,
            sdt TEXT,
            dich_vu TEXT,
            to_thu_goc TEXT,
            khu_vuc TEXT,
            hinh_thuc TEXT,
            ghi_chu TEXT,
            latitude REAL,
            longitude REAL,
            co_thay_doi INTEGER DEFAULT 0,
            updated_at TEXT,
            PRIMARY KEY (user_id, ma_tb)
          )
        ''');

        await db.execute('''
          CREATE TABLE khach_hang (
            user_id TEXT NOT NULL,
            ma_tb TEXT NOT NULL,
            ho_ten TEXT,
            dia_chi TEXT,
            sdt TEXT,
            dich_vu TEXT,
            to_thu_goc TEXT,
            khu_vuc TEXT,
            hinh_thuc TEXT,
            ghi_chu TEXT,
            dau_ky INTEGER DEFAULT 0,
            ton_cuoc INTEGER DEFAULT 0,
            du_kien_chan TEXT,
            trang_thai_tb TEXT,
            trang_thai INTEGER DEFAULT 0,
            ngay_cap_nhat TEXT,
            gio_cap_nhat TEXT,
            con_ton_cuoc INTEGER DEFAULT 1,
            co_thay_doi INTEGER DEFAULT 0,
            updated_at TEXT,
            billing_cycle TEXT,
            PRIMARY KEY (user_id, ma_tb)
          )
        ''');
        await db.execute('''
          CREATE TABLE local_snapshot_backup (
            user_id TEXT PRIMARY KEY,
            contents TEXT NOT NULL,
            updated_at TEXT NOT NULL
          )
        ''');
        await _createRenewalsTable(db);
        await _createTaskNotesTables(db);
        await _createIndexes(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS so_tay_khach_hang (
            ma_tb TEXT PRIMARY KEY,
            ho_ten TEXT,
            dia_chi TEXT,
            sdt TEXT,
            dich_vu TEXT,
            to_thu_goc TEXT,
            khu_vuc TEXT,
            hinh_thuc TEXT,
            ghi_chu TEXT,
            latitude REAL,
            longitude REAL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS khach_hang (
            ma_tb TEXT PRIMARY KEY,
            ho_ten TEXT,
            dia_chi TEXT,
            sdt TEXT,
            dich_vu TEXT,
            to_thu_goc TEXT,
            khu_vuc TEXT,
            hinh_thuc TEXT,
            ghi_chu TEXT,
            dau_ky INTEGER DEFAULT 0,
            ton_cuoc INTEGER DEFAULT 0,
            du_kien_chan TEXT,
            trang_thai_tb TEXT,
            trang_thai INTEGER DEFAULT 0,
            ngay_cap_nhat TEXT,
            gio_cap_nhat TEXT,
            con_ton_cuoc INTEGER DEFAULT 1
          )
        ''');
        if (oldVersion < 2) {
          await _ensureColumn(db, 'khach_hang', 'dau_ky', 'INTEGER DEFAULT 0');
          await _ensureColumn(db, 'khach_hang', 'gio_cap_nhat', 'TEXT');
          await _ensureColumn(
            db,
            'khach_hang',
            'con_ton_cuoc',
            'INTEGER DEFAULT 1',
          );
        }
        if (oldVersion < 4) {
          await _ensureColumn(db, 'khach_hang', 'trang_thai_tb', 'TEXT');
        }
        await _ensureColumn(db, 'so_tay_khach_hang', 'latitude', 'REAL');
        await _ensureColumn(db, 'so_tay_khach_hang', 'longitude', 'REAL');
        await _ensureColumn(
          db,
          'so_tay_khach_hang',
          'co_thay_doi',
          'INTEGER DEFAULT 0',
        );
        await _ensureColumn(
          db,
          'khach_hang',
          'co_thay_doi',
          'INTEGER DEFAULT 0',
        );
        if (oldVersion < 5) {
          await _migrateToUserScopedSchema(db);
        }
        await _ensureColumn(db, 'so_tay_khach_hang', 'updated_at', 'TEXT');
        await _ensureColumn(db, 'khach_hang', 'updated_at', 'TEXT');
        await _ensureColumn(db, 'khach_hang', 'billing_cycle', 'TEXT');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS local_snapshot_backup (
            user_id TEXT PRIMARY KEY,
            contents TEXT NOT NULL,
            updated_at TEXT NOT NULL
          )
        ''');
        if (oldVersion < 9) await _createRenewalsTable(db);
        if (oldVersion < 10) await _createTaskNotesTables(db);
        await _createIndexes(db);
      },
    );
    return _db!;
  }

  static Future<void> _ensureColumn(
    DatabaseExecutor database,
    String table,
    String column,
    String declaration,
  ) async {
    final columns = await database.rawQuery('PRAGMA table_info($table)');
    if (!columns.any((entry) => entry['name'] == column)) {
      await database.execute(
        'ALTER TABLE $table ADD COLUMN $column $declaration',
      );
    }
  }

  static Future<void> _createIndexes(DatabaseExecutor database) async {
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_so_tay_user_id '
      'ON so_tay_khach_hang(user_id)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_khach_hang_user_id '
      'ON khach_hang(user_id)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_khach_hang_user_area '
      'ON khach_hang(user_id, khu_vuc)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_khach_hang_user_status '
      'ON khach_hang(user_id, trang_thai)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_kh_filter '
      'ON khach_hang(user_id, con_ton_cuoc, trang_thai)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_kh_khuvuc '
      'ON khach_hang(user_id, khu_vuc)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_gia_han_user_expire '
      'ON gia_han_khach_hang(user_id, ngay_het_han)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_ghi_chu_sort '
      'ON ghi_chu(user_id, is_done, is_starred, ngay_hen, gio_hen)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_ghi_chu_group '
      'ON ghi_chu(user_id, nhom_id, is_deleted)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_ghi_chu_google_id '
      "ON ghi_chu(user_id, google_task_id) WHERE google_task_id != ''",
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_nhom_ghi_chu_user '
      'ON nhom_ghi_chu(user_id, ten_nhom)',
    );
  }

  static Future<void> _createRenewalsTable(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS gia_han_khach_hang (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        ma_tb TEXT NOT NULL,
        ho_ten TEXT NOT NULL,
        sdt TEXT NOT NULL DEFAULT '',
        dia_chi TEXT NOT NULL DEFAULT '',
        ngay_gia_han TEXT NOT NULL,
        so_thang INTEGER NOT NULL,
        ngay_het_han TEXT NOT NULL,
        ghi_chu TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL,
        co_thay_doi INTEGER NOT NULL DEFAULT 1,
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  static Future<void> _createTaskNotesTables(
    DatabaseExecutor database,
  ) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS nhom_ghi_chu (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        ten_nhom TEXT NOT NULL,
        google_tasklist_id TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL,
        co_thay_doi INTEGER NOT NULL DEFAULT 1
      )
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS ghi_chu (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        nhom_id TEXT NOT NULL,
        tieu_de TEXT NOT NULL,
        noi_dung TEXT NOT NULL DEFAULT '',
        ngay_hen TEXT NOT NULL DEFAULT '',
        gio_hen TEXT NOT NULL DEFAULT '',
        is_done INTEGER NOT NULL DEFAULT 0,
        is_starred INTEGER NOT NULL DEFAULT 0,
        ma_tb_lien_ket TEXT NOT NULL DEFAULT '',
        sync_google INTEGER NOT NULL DEFAULT 1,
        google_task_id TEXT NOT NULL DEFAULT '',
        google_tasklist_id TEXT NOT NULL DEFAULT '',
        sync_status INTEGER NOT NULL DEFAULT 1,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL,
        co_thay_doi INTEGER NOT NULL DEFAULT 1
      )
    ''');
  }

  static Future<void> _migrateToUserScopedSchema(Database database) async {
    await database.execute('''
      CREATE TABLE so_tay_khach_hang_v5 (
        user_id TEXT NOT NULL,
        ma_tb TEXT NOT NULL,
        ho_ten TEXT,
        dia_chi TEXT,
        sdt TEXT,
        dich_vu TEXT,
        to_thu_goc TEXT,
        khu_vuc TEXT,
        hinh_thuc TEXT,
        ghi_chu TEXT,
        latitude REAL,
        longitude REAL,
        co_thay_doi INTEGER DEFAULT 0,
        PRIMARY KEY (user_id, ma_tb)
      )
    ''');
    await database.execute(
      '''
      INSERT INTO so_tay_khach_hang_v5 (
        user_id, ma_tb, ho_ten, dia_chi, sdt, dich_vu, to_thu_goc,
        khu_vuc, hinh_thuc, ghi_chu, latitude, longitude, co_thay_doi
      )
      SELECT ?, ma_tb, ho_ten, dia_chi, sdt, dich_vu, to_thu_goc,
             khu_vuc, hinh_thuc, ghi_chu, latitude, longitude, co_thay_doi
      FROM so_tay_khach_hang
      ''',
      [_legacyUserId],
    );
    await database.execute('DROP TABLE so_tay_khach_hang');
    await database.execute(
      'ALTER TABLE so_tay_khach_hang_v5 RENAME TO so_tay_khach_hang',
    );

    await database.execute('''
      CREATE TABLE khach_hang_v5 (
        user_id TEXT NOT NULL,
        ma_tb TEXT NOT NULL,
        ho_ten TEXT,
        dia_chi TEXT,
        sdt TEXT,
        dich_vu TEXT,
        to_thu_goc TEXT,
        khu_vuc TEXT,
        hinh_thuc TEXT,
        ghi_chu TEXT,
        dau_ky INTEGER DEFAULT 0,
        ton_cuoc INTEGER DEFAULT 0,
        du_kien_chan TEXT,
        trang_thai_tb TEXT,
        trang_thai INTEGER DEFAULT 0,
        ngay_cap_nhat TEXT,
        gio_cap_nhat TEXT,
        con_ton_cuoc INTEGER DEFAULT 1,
        co_thay_doi INTEGER DEFAULT 0,
        PRIMARY KEY (user_id, ma_tb)
      )
    ''');
    await database.execute(
      '''
      INSERT INTO khach_hang_v5 (
        user_id, ma_tb, ho_ten, dia_chi, sdt, dich_vu, to_thu_goc,
        khu_vuc, hinh_thuc, ghi_chu, dau_ky, ton_cuoc, du_kien_chan,
        trang_thai_tb, trang_thai, ngay_cap_nhat, gio_cap_nhat, con_ton_cuoc,
        co_thay_doi
      )
      SELECT ?, ma_tb, ho_ten, dia_chi, sdt, dich_vu, to_thu_goc,
             khu_vuc, hinh_thuc, ghi_chu, dau_ky, ton_cuoc, du_kien_chan,
             trang_thai_tb, trang_thai, ngay_cap_nhat, gio_cap_nhat,
             con_ton_cuoc, co_thay_doi
      FROM khach_hang
      ''',
      [_legacyUserId],
    );
    await database.execute('DROP TABLE khach_hang');
    await database.execute('ALTER TABLE khach_hang_v5 RENAME TO khach_hang');
  }

  static Future<Map<String, dynamic>> readLocalSnapshot() async {
    final userId = currentUserId;
    final database = await db;
    final rows = await database.transaction((transaction) async {
      final currentRows = await transaction.query(
        'khach_hang',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final notebookRows = await transaction.query(
        'so_tay_khach_hang',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final renewalRows = await transaction.query(
        'gia_han_khach_hang',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final groupRows = await transaction.query(
        'nhom_ghi_chu',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final taskRows = await transaction.query(
        'ghi_chu',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      return (
        current: currentRows,
        notebook: notebookRows,
        renewals: renewalRows,
        groups: groupRows,
        tasks: taskRows,
      );
    });
    final currentRows = rows.current;
    final notebookRows = rows.notebook;
    final renewalRows = rows.renewals;
    final groupRows = rows.groups;
    final taskRows = rows.tasks;
    final notebookByAccount = {
      for (final row in notebookRows) row['ma_tb'].toString(): row,
    };
    final records = <String, Map<String, dynamic>>{
      for (final row in currentRows)
        row['ma_tb'].toString(): Map<String, dynamic>.from(row),
    };

    for (final row in notebookRows) {
      final account = row['ma_tb'].toString();
      final record = records.putIfAbsent(account, () => {'ma_tb': account});
      for (final field in const [
        'ho_ten',
        'dia_chi',
        'sdt',
        'dich_vu',
        'to_thu_goc',
        'khu_vuc',
        'hinh_thuc',
        'ghi_chu',
      ]) {
        final value = row[field];
        if (value != null && value.toString().trim().isNotEmpty) {
          record[field] = value;
        }
      }
      for (final field in const ['latitude', 'longitude']) {
        if (row[field] != null) record[field] = row[field];
      }
    }

    final soTay =
        records.values
            .map(
              (record) => {
                for (final field in const [
                  'ma_tb',
                  'ho_ten',
                  'dia_chi',
                  'sdt',
                  'dich_vu',
                  'to_thu_goc',
                  'khu_vuc',
                  'hinh_thuc',
                  'ghi_chu',
                ])
                  if (record.containsKey(field)) field: record[field],
                'lat': record['latitude'],
                'lng': record['longitude'],
                'updated_at':
                    notebookByAccount[record['ma_tb']
                        .toString()]?['updated_at'],
              },
            )
            .toList()
          ..sort(
            (a, b) => a['ma_tb'].toString().compareTo(b['ma_tb'].toString()),
          );
    final kyCuoc =
        currentRows
            .map(
              (row) => {
                for (final field in const [
                  'ma_tb',
                  'billing_cycle',
                  'dau_ky',
                  'ton_cuoc',
                  'con_ton_cuoc',
                  'trang_thai',
                  'du_kien_chan',
                  'trang_thai_tb',
                  'ngay_cap_nhat',
                  'gio_cap_nhat',
                  'updated_at',
                ])
                  if (row.containsKey(field)) field: row[field],
              },
            )
            .toList()
          ..sort(
            (a, b) => a['ma_tb'].toString().compareTo(b['ma_tb'].toString()),
          );
    final giaHan =
        renewalRows
            .map(
              (row) => {
                for (final field in const [
                  'id',
                  'ma_tb',
                  'ho_ten',
                  'sdt',
                  'dia_chi',
                  'ngay_gia_han',
                  'so_thang',
                  'ngay_het_han',
                  'ghi_chu',
                  'updated_at',
                  'is_deleted',
                ])
                  field: row[field],
              },
            )
            .toList()
          ..sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    final nhomGhiChu = groupRows
        .map(
          (row) => {
            for (final field in const [
              'id',
              'ten_nhom',
              'google_tasklist_id',
              'updated_at',
            ])
              field: row[field],
          },
        )
        .toList()
      ..sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    final ghiChu = taskRows
        .map(
          (row) => {
            for (final field in const [
              'id',
              'nhom_id',
              'tieu_de',
              'noi_dung',
              'ngay_hen',
              'gio_hen',
              'is_done',
              'is_starred',
              'ma_tb_lien_ket',
              'sync_google',
              'google_task_id',
              'google_tasklist_id',
              'sync_status',
              'is_deleted',
              'updated_at',
            ])
              field: row[field],
          },
        )
        .toList()
      ..sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    final billingCycles = currentRows
        .map((row) => row['billing_cycle'])
        .whereType<String>()
        .where((cycle) => _isValidBillingCycle(cycle))
        .toSet();
    if (billingCycles.length > 1) {
      throw StateError(
        'Dữ liệu trên máy đang chứa nhiều kỳ cước. Hãy chọn một kỳ chuẩn '
        'trước khi đồng bộ.',
      );
    }

    return {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 5,
      'owner_uid': userId,
      'billing_cycle': billingCycles.length == 1 ? billingCycles.single : null,
      'exported_at': DateTime.now().toIso8601String(),
      'so_tay': soTay,
      'ky_cuoc': kyCuoc,
      'gia_han': giaHan,
      'nhom_ghi_chu': nhomGhiChu,
      'ghi_chu': ghiChu,
    };
  }

  static MergePreview mergeSnapshots(
    Map<String, dynamic> localData,
    Map<String, dynamic> cloudData,
  ) {
    final local = _normalizeSnapshot(localData);
    final cloud = _normalizeSnapshot(cloudData);
    final localOwner = local['owner_uid'];
    final cloudOwner = cloud['owner_uid'];
    if (localOwner != null && cloudOwner != null && localOwner != cloudOwner) {
      throw StateError(
        'Không thể gộp bản sao lưu thuộc hai tài khoản Firebase khác nhau.',
      );
    }
    final localCycle = local['billing_cycle'] as String?;
    final cloudCycle = cloud['billing_cycle'] as String?;
    final mergedRenewals = _mergeRenewalRecords(
      local['gia_han'] as List<Map<String, dynamic>>,
      cloud['gia_han'] as List<Map<String, dynamic>>,
    );
    final mergedGroups = _mergeTaskGroups(
      local['nhom_ghi_chu'] as List<Map<String, dynamic>>,
      cloud['nhom_ghi_chu'] as List<Map<String, dynamic>>,
    );
    final mergedTasks = _mergeTasks(
      local['ghi_chu'] as List<Map<String, dynamic>>,
      cloud['ghi_chu'] as List<Map<String, dynamic>>,
    );
    final localHasData =
        (local['so_tay'] as List<Map<String, dynamic>>).isNotEmpty ||
        (local['ky_cuoc'] as List<Map<String, dynamic>>).isNotEmpty;
    final cloudHasData =
        (cloud['so_tay'] as List<Map<String, dynamic>>).isNotEmpty ||
        (cloud['ky_cuoc'] as List<Map<String, dynamic>>).isNotEmpty;
    if (localHasData &&
        cloudHasData &&
        localCycle != cloudCycle &&
        (localCycle != null || cloudCycle != null)) {
      final localIsNewer =
          localCycle != null &&
          (cloudCycle == null || localCycle.compareTo(cloudCycle) >= 0);
      final selected = {
        ...(localIsNewer ? local : cloud),
        'gia_han': mergedRenewals,
        'nhom_ghi_chu': mergedGroups,
        'ghi_chu': mergedTasks,
      };
      final selectedPayments =
          selected['ky_cuoc'] as List<Map<String, dynamic>>;
      return MergePreview(
        mergedData: selected,
        addedCount: 0,
        changedList: const [],
        preservedPendingCount: selectedPayments.where((row) {
          final status = (row['trang_thai'] as num?)?.toInt() ?? 0;
          return status == 1 || status == 3;
        }).length,
        localCustomerCount:
            (local['so_tay'] as List<Map<String, dynamic>>).length,
        cloudCustomerCount:
            (cloud['so_tay'] as List<Map<String, dynamic>>).length,
        localRenewalCount:
            (local['gia_han'] as List<Map<String, dynamic>>).length,
        cloudRenewalCount:
            (cloud['gia_han'] as List<Map<String, dynamic>>).length,
        localSnapshot: local,
        cloudSnapshot: cloud,
        hasBillingCycleMismatch: true,
      );
    }
    final localSoTay = {
      for (final row in local['so_tay'] as List<Map<String, dynamic>>)
        row['ma_tb'] as String: row,
    };
    final cloudSoTay = {
      for (final row in cloud['so_tay'] as List<Map<String, dynamic>>)
        row['ma_tb'] as String: row,
    };
    final accountIds = {...localSoTay.keys, ...cloudSoTay.keys};
    final mergedSoTay = <String, Map<String, dynamic>>{};

    for (final account in accountIds) {
      final localRow = localSoTay[account];
      final cloudRow = cloudSoTay[account];
      if (localRow == null) {
        mergedSoTay[account] = Map<String, dynamic>.from(cloudRow!);
        continue;
      }
      if (cloudRow == null) {
        mergedSoTay[account] = Map<String, dynamic>.from(localRow);
        continue;
      }

      final localIsNewer =
          _compareTimestamps(localRow['updated_at'], cloudRow['updated_at']) >=
          0;
      final preferred = localIsNewer ? localRow : cloudRow;
      final fallback = localIsNewer ? cloudRow : localRow;
      final merged = <String, dynamic>{'ma_tb': account};
      for (final field in const [
        'ho_ten',
        'dia_chi',
        'sdt',
        'dich_vu',
        'to_thu_goc',
        'khu_vuc',
        'hinh_thuc',
        'ghi_chu',
        'lat',
        'lng',
      ]) {
        final preferredValue = preferred[field];
        final fallbackValue = fallback[field];
        merged[field] = _isEmptySnapshotValue(preferredValue)
            ? fallbackValue
            : preferredValue;
      }
      merged['updated_at'] = _laterTimestamp(
        localRow['updated_at'],
        cloudRow['updated_at'],
      );
      mergedSoTay[account] = merged;
    }

    final localKyCuoc = {
      for (final row in local['ky_cuoc'] as List<Map<String, dynamic>>)
        row['ma_tb'] as String: row,
    };
    final cloudKyCuoc = {
      for (final row in cloud['ky_cuoc'] as List<Map<String, dynamic>>)
        row['ma_tb'] as String: row,
    };
    final paymentIds = {...localKyCuoc.keys, ...cloudKyCuoc.keys};
    final mergedKyCuoc = <Map<String, dynamic>>[];
    for (final account in paymentIds) {
      final localRow = localKyCuoc[account];
      final cloudRow = cloudKyCuoc[account];
      late Map<String, dynamic> selected;
      if (localRow != null && cloudRow != null) {
        final localIsNewer =
            _compareTimestamps(
              localRow['updated_at'],
              cloudRow['updated_at'],
            ) >=
            0;
        final preferred = localIsNewer ? localRow : cloudRow;
        final fallback = localIsNewer ? cloudRow : localRow;
        selected = Map<String, dynamic>.from(preferred);
        for (final field in const [
          'billing_cycle',
          'dau_ky',
          'ton_cuoc',
          'con_ton_cuoc',
          'trang_thai',
          'du_kien_chan',
          'trang_thai_tb',
          'ngay_cap_nhat',
          'gio_cap_nhat',
        ]) {
          if (selected[field] == null) selected[field] = fallback[field];
        }
        selected['updated_at'] = _laterTimestamp(
          localRow['updated_at'],
          cloudRow['updated_at'],
        );
      } else {
        selected = localRow ?? cloudRow!;
      }
      mergedKyCuoc.add(Map<String, dynamic>.from(selected));
    }

    for (final payment in mergedKyCuoc) {
      final account = payment['ma_tb'] as String;
      mergedSoTay.putIfAbsent(account, () => {'ma_tb': account});
    }
    final changedList = <Map<String, dynamic>>[];
    for (final entry in mergedSoTay.entries) {
      final oldMethod = (localSoTay[entry.key]?['hinh_thuc'] ?? '')
          .toString()
          .trim();
      final newMethod = (entry.value['hinh_thuc'] ?? '').toString().trim();
      if (localSoTay.containsKey(entry.key) && oldMethod != newMethod) {
        changedList.add({
          'ma_tb': entry.key,
          'old_hinh_thuc': oldMethod,
          'new_hinh_thuc': newMethod,
        });
      }
    }
    final mergedSoTayRows = mergedSoTay.values.toList()
      ..sort((a, b) => a['ma_tb'].toString().compareTo(b['ma_tb'].toString()));
    mergedKyCuoc.sort(
      (a, b) => a['ma_tb'].toString().compareTo(b['ma_tb'].toString()),
    );
    final mergedData = <String, dynamic>{
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 5,
      'owner_uid': local['owner_uid'] ?? cloud['owner_uid'],
      'billing_cycle': localCycle ?? cloudCycle,
      'exported_at': DateTime.now().toIso8601String(),
      'so_tay': mergedSoTayRows,
      'ky_cuoc': mergedKyCuoc,
      'gia_han': mergedRenewals,
      'nhom_ghi_chu': mergedGroups,
      'ghi_chu': mergedTasks,
    };
    return MergePreview(
      mergedData: mergedData,
      addedCount:
          accountIds.length -
          localSoTay.keys.toSet().intersection(cloudSoTay.keys.toSet()).length,
      changedList: changedList,
      preservedPendingCount: mergedKyCuoc.where((row) {
        final status = (row['trang_thai'] as num?)?.toInt() ?? 0;
        return status == 1 || status == 3;
      }).length,
      localCustomerCount: localSoTay.length,
      cloudCustomerCount: cloudSoTay.length,
      localRenewalCount:
          (local['gia_han'] as List<Map<String, dynamic>>).length,
      cloudRenewalCount:
          (cloud['gia_han'] as List<Map<String, dynamic>>).length,
    );
  }

  static Map<String, dynamic> _normalizeSnapshot(
    Map<String, dynamic> snapshot,
  ) {
    if (snapshot['format'] != 'app_thu_cuoc_notebook_backup') {
      throw const FormatException('Định dạng file sao lưu không được hỗ trợ.');
    }
    final ownerUid = snapshot['owner_uid'];
    if (ownerUid != null && (ownerUid is! String || ownerUid.trim().isEmpty)) {
      throw const FormatException('owner_uid không hợp lệ.');
    }
    if (ownerUid is String && ownerUid.trim() != ownerUid) {
      throw const FormatException('owner_uid không hợp lệ.');
    }
    final rawBillingCycle = snapshot['billing_cycle'];
    if (rawBillingCycle != null &&
        (rawBillingCycle is! String ||
            !_isValidBillingCycle(rawBillingCycle))) {
      throw const FormatException('billing_cycle không hợp lệ.');
    }
    final version = snapshot['version'];
    final metadata = <String, dynamic>{
      'format': 'app_thu_cuoc_notebook_backup',
      'version': version == 5 ? 5 : 4,
      'exported_at': snapshot['exported_at']?.toString(),
    };
    if (ownerUid != null) metadata['owner_uid'] = ownerUid;
    if (rawBillingCycle != null) metadata['billing_cycle'] = rawBillingCycle;
    if (version == 1 || version == 2) {
      final rawCustomers = snapshot['customers'];
      if (rawCustomers is! List) {
        throw const FormatException('Danh sách khách hàng không hợp lệ.');
      }
      final soTay = <Map<String, dynamic>>[];
      final kyCuoc = <Map<String, dynamic>>[];
      final accounts = <String>{};
      for (final entry in rawCustomers) {
        if (entry is! Map<String, dynamic>) {
          throw const FormatException('Bản ghi khách hàng không hợp lệ.');
        }
        final row = _normalizeSoTayRecord(entry);
        if (!accounts.add(row['ma_tb'] as String)) {
          throw FormatException('Mã account bị trùng: ${row['ma_tb']}.');
        }
        soTay.add(row);
        final payment = _legacyPaymentFromNotebook(
          entry,
          rawBillingCycle as String?,
        );
        if (payment != null) kyCuoc.add(payment);
      }
      return {
        ...metadata,
        'so_tay': soTay,
        'ky_cuoc': kyCuoc,
        'gia_han': <Map<String, dynamic>>[],
        'nhom_ghi_chu': <Map<String, dynamic>>[],
        'ghi_chu': <Map<String, dynamic>>[],
      };
    }
    if ((version != 3 && version != 4 && version != 5) ||
        snapshot['so_tay'] is! List ||
        snapshot['ky_cuoc'] is! List) {
      throw const FormatException('Định dạng file sao lưu không được hỗ trợ.');
    }
    final rawRenewals = snapshot['gia_han'];
    if ((version == 4 && rawRenewals is! List) ||
        (rawRenewals != null && rawRenewals is! List)) {
      throw const FormatException('Danh sách gia hạn không hợp lệ.');
    }
    final rawGroups = snapshot['nhom_ghi_chu'];
    final rawTasks = snapshot['ghi_chu'];
    if ((version == 5 && (rawGroups is! List || rawTasks is! List)) ||
        (rawGroups != null && rawGroups is! List) ||
        (rawTasks != null && rawTasks is! List)) {
      throw const FormatException('Danh sách ghi chú không hợp lệ.');
    }

    final soTayRows = <Map<String, dynamic>>[];
    final legacyPayments = <String, Map<String, dynamic>>{};
    final soTayIds = <String>{};
    for (final entry in snapshot['so_tay'] as List) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Bản ghi Sổ tay không hợp lệ.');
      }
      final row = _normalizeSoTayRecord(entry);
      if (!soTayIds.add(row['ma_tb'] as String)) {
        throw FormatException('Mã account bị trùng: ${row['ma_tb']}.');
      }
      soTayRows.add(row);
      final payment = _legacyPaymentFromNotebook(
        entry,
        rawBillingCycle as String?,
      );
      if (payment != null) {
        legacyPayments[row['ma_tb'] as String] = payment;
      }
    }
    final kyCuocRowsByAccount = <String, Map<String, dynamic>>{
      ...legacyPayments,
    };
    final kyCuocIds = <String>{};
    for (final entry in snapshot['ky_cuoc'] as List) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Bản ghi kỳ cước không hợp lệ.');
      }
      final row = _normalizePaymentRecord(
        entry,
        defaultBillingCycle: rawBillingCycle as String?,
      );
      if (!kyCuocIds.add(row['ma_tb'] as String)) {
        throw FormatException(
          'Mã account bị trùng trong kỳ cước: ${row['ma_tb']}.',
        );
      }
      final account = row['ma_tb'] as String;
      final legacyPayment = kyCuocRowsByAccount[account];
      kyCuocRowsByAccount[account] = {...?legacyPayment, ...row};
    }
    for (final notebook in soTayRows) {
      final account = notebook['ma_tb'] as String;
      kyCuocRowsByAccount.putIfAbsent(
        account,
        () => {
          'ma_tb': account,
          'billing_cycle': rawBillingCycle,
          'dau_ky': 0,
          'ton_cuoc': 0,
          'con_ton_cuoc': 1,
          'trang_thai': 0,
          'updated_at': null,
        },
      );
    }
    for (final payment in kyCuocRowsByAccount.values) {
      final account = payment['ma_tb'] as String;
      if (soTayIds.add(account)) {
        soTayRows.add(_normalizeSoTayRecord({'ma_tb': account}));
      }
    }
    final kyCuocRows = kyCuocRowsByAccount.values.toList()
      ..sort((a, b) => a['ma_tb'].toString().compareTo(b['ma_tb'].toString()));
    final giaHanRows = <Map<String, dynamic>>[];
    final renewalIds = <String>{};
    for (final entry in (rawRenewals as List? ?? const [])) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Bản ghi gia hạn không hợp lệ.');
      }
      final row = _normalizeRenewalRecord(entry);
      if (!renewalIds.add(row['id'] as String)) {
        throw FormatException('ID gia hạn bị trùng: ${row['id']}.');
      }
      giaHanRows.add(row);
    }
    giaHanRows.sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    final groups = <Map<String, dynamic>>[];
    final groupIds = <String>{};
    for (final entry in (rawGroups as List? ?? const [])) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Nhóm ghi chú không hợp lệ.');
      }
      final group = _normalizeTaskGroup(entry);
      if (!groupIds.add(group['id'] as String)) {
        throw FormatException('ID nhóm ghi chú bị trùng: ${group['id']}.');
      }
      groups.add(group);
    }
    groups.sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    final tasks = <Map<String, dynamic>>[];
    final taskIds = <String>{};
    for (final entry in (rawTasks as List? ?? const [])) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Bản ghi ghi chú không hợp lệ.');
      }
      final task = _normalizeTaskNote(entry);
      if (!taskIds.add(task['id'] as String)) {
        throw FormatException('ID ghi chú bị trùng: ${task['id']}.');
      }
      tasks.add(task);
    }
    tasks.sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    if (metadata['billing_cycle'] == null) {
      final cycles = kyCuocRows
          .map((row) => row['billing_cycle'])
          .whereType<String>()
          .where(_isValidBillingCycle)
          .toSet();
      if (cycles.length > 1) {
        throw const FormatException(
          'Bản sao lưu chứa dữ liệu của nhiều kỳ cước.',
        );
      }
      if (cycles.length == 1) metadata['billing_cycle'] = cycles.single;
    } else {
      final conflictingCycle = kyCuocRows.any((row) {
        final cycle = row['billing_cycle'];
        return cycle != null && cycle != metadata['billing_cycle'];
      });
      if (conflictingCycle) {
        throw const FormatException(
          'Kỳ cước trong bản ghi không khớp với kỳ cước của bản sao lưu.',
        );
      }
    }
    return {
      ...metadata,
      'so_tay': soTayRows,
      'ky_cuoc': kyCuocRows,
      'gia_han': giaHanRows,
      'nhom_ghi_chu': groups,
      'ghi_chu': tasks,
    };
  }

  static Map<String, dynamic> _normalizeTaskGroup(Map<String, dynamic> row) {
    final id = row['id'];
    final name = row['ten_nhom'];
    final taskListId = row['google_tasklist_id'] ?? '';
    final updatedAt = row['updated_at'];
    if (id is! String ||
        id.trim().isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        taskListId is! String ||
        updatedAt is! String ||
        DateTime.tryParse(updatedAt) == null) {
      throw const FormatException('Nhóm ghi chú không hợp lệ.');
    }
    return {
      'id': id,
      'ten_nhom': name,
      'google_tasklist_id': taskListId,
      'updated_at': updatedAt,
    };
  }

  static Map<String, dynamic> _normalizeTaskNote(Map<String, dynamic> row) {
    String requiredText(String field) {
      final value = row[field];
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('$field không hợp lệ trong ghi chú.');
      }
      return value;
    }

    String optionalText(String field) {
      final value = row[field] ?? '';
      if (value is! String) {
        throw FormatException('$field không hợp lệ trong ghi chú.');
      }
      return value;
    }

    int flag(String field, {int? maximum}) {
      final value = row[field] ?? 0;
      if (value is! num ||
          value.toInt() != value ||
          value < 0 ||
          (maximum != null && value > maximum)) {
        throw FormatException('$field không hợp lệ trong ghi chú.');
      }
      return value.toInt();
    }

    final date = optionalText('ngay_hen');
    if (date.isNotEmpty) {
      final parsedDate = DateTime.tryParse(date);
      if (parsedDate == null || _formatDateOnly(parsedDate) != date) {
        throw const FormatException('ngay_hen không hợp lệ trong ghi chú.');
      }
    }
    final time = optionalText('gio_hen');
    if (time.isNotEmpty &&
        !RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').hasMatch(time)) {
      throw const FormatException('gio_hen không hợp lệ trong ghi chú.');
    }
    final updatedAt = requiredText('updated_at');
    if (DateTime.tryParse(updatedAt) == null) {
      throw const FormatException('updated_at không hợp lệ trong ghi chú.');
    }
    return {
      'id': requiredText('id'),
      'nhom_id': requiredText('nhom_id'),
      'tieu_de': requiredText('tieu_de'),
      'noi_dung': optionalText('noi_dung'),
      'ngay_hen': date,
      'gio_hen': time,
      'is_done': flag('is_done', maximum: 1),
      'is_starred': flag('is_starred', maximum: 1),
      'ma_tb_lien_ket': optionalText('ma_tb_lien_ket'),
      'sync_google': flag('sync_google', maximum: 1),
      'google_task_id': optionalText('google_task_id'),
      'google_tasklist_id': optionalText('google_tasklist_id'),
      'sync_status': flag('sync_status', maximum: 2),
      'is_deleted': flag('is_deleted', maximum: 1),
      'updated_at': updatedAt,
    };
  }

  static List<Map<String, dynamic>> _mergeRenewalRecords(
    List<Map<String, dynamic>> localRows,
    List<Map<String, dynamic>> cloudRows,
  ) {
    final localById = {for (final row in localRows) row['id'] as String: row};
    final cloudById = {for (final row in cloudRows) row['id'] as String: row};
    final ids = {...localById.keys, ...cloudById.keys};
    final merged = <Map<String, dynamic>>[];
    for (final id in ids) {
      final localRow = localById[id];
      final cloudRow = cloudById[id];
      if (localRow == null) {
        merged.add(Map<String, dynamic>.from(cloudRow!));
      } else if (cloudRow == null) {
        merged.add(Map<String, dynamic>.from(localRow));
      } else {
        final selected =
            _compareTimestamps(
                  localRow['updated_at'],
                  cloudRow['updated_at'],
                ) >=
                0
            ? localRow
            : cloudRow;
        merged.add(Map<String, dynamic>.from(selected));
      }
    }
    merged.sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    return merged;
  }

  static List<Map<String, dynamic>> _mergeTaskGroups(
    List<Map<String, dynamic>> localRows,
    List<Map<String, dynamic>> cloudRows,
  ) {
    final localById = {for (final row in localRows) row['id'] as String: row};
    final cloudById = {for (final row in cloudRows) row['id'] as String: row};
    final ids = {...localById.keys, ...cloudById.keys};
    final merged = <Map<String, dynamic>>[];
    for (final id in ids) {
      final localRow = localById[id];
      final cloudRow = cloudById[id];
      if (localRow == null) {
        merged.add(Map<String, dynamic>.from(cloudRow!));
      } else if (cloudRow == null) {
        merged.add(Map<String, dynamic>.from(localRow));
      } else {
        final selected =
            _compareTimestamps(
                  localRow['updated_at'],
                  cloudRow['updated_at'],
                ) >=
                0
            ? localRow
            : cloudRow;
        merged.add(Map<String, dynamic>.from(selected));
      }
    }
    merged.sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    return merged;
  }

  static List<Map<String, dynamic>> _mergeTasks(
    List<Map<String, dynamic>> localRows,
    List<Map<String, dynamic>> cloudRows,
  ) {
    final localById = {for (final row in localRows) row['id'] as String: row};
    final cloudById = {for (final row in cloudRows) row['id'] as String: row};
    final ids = {...localById.keys, ...cloudById.keys};
    final merged = <Map<String, dynamic>>[];
    for (final id in ids) {
      final localRow = localById[id];
      final cloudRow = cloudById[id];
      if (localRow == null) {
        merged.add(Map<String, dynamic>.from(cloudRow!));
      } else if (cloudRow == null) {
        merged.add(Map<String, dynamic>.from(localRow));
      } else {
        final hasPendingLocalSync =
            (localRow['sync_status'] as num?)?.toInt() != 0;
        final hasPendingCloudSync =
            (cloudRow['sync_status'] as num?)?.toInt() != 0;
        final selected = hasPendingLocalSync ||
                (!hasPendingCloudSync &&
                _compareTimestamps(
                      localRow['updated_at'],
                      cloudRow['updated_at'],
                    ) >=
                    0)
            ? localRow
            : cloudRow;
        merged.add(Map<String, dynamic>.from(selected));
      }
    }
    merged.sort((a, b) => a['id'].toString().compareTo(b['id'].toString()));
    return merged;
  }

  static Map<String, dynamic> _normalizeSoTayRecord(Map<String, dynamic> row) {
    final account = (row['ma_tb'] ?? '').toString().trim();
    if (account.isEmpty) {
      throw const FormatException('Có bản ghi thiếu mã account.');
    }
    final latitude = row['lat'] ?? row['latitude'];
    final longitude = row['lng'] ?? row['longitude'];
    if ((latitude == null) != (longitude == null) ||
        (latitude != null &&
            (latitude is! num ||
                longitude is! num ||
                latitude < -90 ||
                latitude > 90 ||
                longitude < -180 ||
                longitude > 180))) {
      throw FormatException('Tọa độ GPS không hợp lệ: $account.');
    }
    final result = <String, dynamic>{'ma_tb': account};
    for (final field in const [
      'ho_ten',
      'dia_chi',
      'sdt',
      'dich_vu',
      'to_thu_goc',
      'khu_vuc',
      'hinh_thuc',
      'ghi_chu',
    ]) {
      final value = row[field];
      if (value != null && value is! String) {
        throw FormatException('$field không hợp lệ: $account.');
      }
      result[field] = value ?? '';
    }
    result['lat'] = latitude?.toDouble();
    result['lng'] = longitude?.toDouble();
    final updatedAt = row['updated_at'];
    if (updatedAt != null) {
      if (updatedAt is! String || DateTime.tryParse(updatedAt) == null) {
        throw FormatException('updated_at không hợp lệ: $account.');
      }
      result['updated_at'] = updatedAt;
    }
    return result;
  }

  static Map<String, dynamic>? _legacyPaymentFromNotebook(
    Map<String, dynamic> row,
    String? billingCycle,
  ) {
    const dynamicFields = [
      'billing_cycle',
      'dau_ky',
      'ton_cuoc',
      'con_ton_cuoc',
      'trang_thai',
      'du_kien_chan',
      'trang_thai_tb',
      'ngay_cap_nhat',
      'gio_cap_nhat',
    ];
    if (!dynamicFields.any(row.containsKey)) return null;
    final account = (row['ma_tb'] ?? '').toString().trim();
    final dynamicRow = <String, dynamic>{
      'ma_tb': account,
      'billing_cycle': row['billing_cycle'] ?? billingCycle,
      'trang_thai': row['trang_thai'] ?? 0,
      for (final field in const ['dau_ky', 'ton_cuoc', 'con_ton_cuoc'])
        if (row[field] != null) field: row[field],
      for (final field in const [
        'du_kien_chan',
        'trang_thai_tb',
        'ngay_cap_nhat',
        'gio_cap_nhat',
      ])
        if (row[field] != null) field: row[field],
    };
    return _normalizePaymentRecord(
      dynamicRow,
      defaultBillingCycle: billingCycle,
    );
  }

  static Map<String, dynamic> _normalizePaymentRecord(
    Map<String, dynamic> row, {
    String? defaultBillingCycle,
  }) {
    final account = (row['ma_tb'] ?? '').toString().trim();
    final rawStatus = row['trang_thai'] ?? 0;
    if (account.isEmpty || rawStatus is! num) {
      throw const FormatException('Bản ghi kỳ cước không hợp lệ.');
    }
    final result = <String, dynamic>{
      'ma_tb': account,
      'trang_thai': rawStatus.toInt(),
    };
    final billingCycle = row['billing_cycle'] ?? defaultBillingCycle;
    if (billingCycle != null &&
        (billingCycle is! String || !_isValidBillingCycle(billingCycle))) {
      throw FormatException('billing_cycle không hợp lệ: $account.');
    }
    if (billingCycle != null) result['billing_cycle'] = billingCycle;
    for (final field in const ['dau_ky', 'ton_cuoc', 'con_ton_cuoc']) {
      final value = row[field];
      if (value != null && value is! num) {
        throw FormatException('$field không hợp lệ: $account.');
      }
      if (value != null) result[field] = value.toInt();
    }
    for (final field in const [
      'du_kien_chan',
      'trang_thai_tb',
      'ngay_cap_nhat',
      'gio_cap_nhat',
    ]) {
      final value = row[field];
      if (value != null && value is! String) {
        throw FormatException('$field không hợp lệ: $account.');
      }
      if (value != null) result[field] = value;
    }
    final updatedAt = row['updated_at'];
    if (updatedAt != null) {
      if (updatedAt is! String || DateTime.tryParse(updatedAt) == null) {
        throw FormatException('updated_at không hợp lệ: $account.');
      }
      result['updated_at'] = updatedAt;
    }
    return result;
  }

  static Map<String, dynamic> _normalizeRenewalRecord(
    Map<String, dynamic> row,
  ) {
    String requiredText(String field) {
      final value = row[field];
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('$field không hợp lệ trong bản ghi gia hạn.');
      }
      return value.trim();
    }

    String optionalText(String field) {
      final value = row[field];
      if (value == null) return '';
      if (value is! String) {
        throw FormatException('$field không hợp lệ trong bản ghi gia hạn.');
      }
      return value;
    }

    String dateOnly(String field) {
      final value = requiredText(field);
      final parsed = DateTime.tryParse(value);
      if (parsed == null || _formatDateOnly(parsed) != value) {
        throw FormatException('$field không hợp lệ trong bản ghi gia hạn.');
      }
      return value;
    }

    final monthsValue = row['so_thang'];
    if (monthsValue is! num ||
        monthsValue.toInt() != monthsValue ||
        monthsValue <= 0) {
      throw const FormatException('Số tháng gia hạn không hợp lệ.');
    }
    final rawDeleted = row['is_deleted'] ?? 0;
    if (rawDeleted is! num ||
        (rawDeleted.toInt() != 0 && rawDeleted.toInt() != 1)) {
      throw const FormatException('Trạng thái xóa gia hạn không hợp lệ.');
    }
    final updatedAt = requiredText('updated_at');
    if (DateTime.tryParse(updatedAt) == null) {
      throw const FormatException('updated_at của gia hạn không hợp lệ.');
    }
    return {
      'id': requiredText('id'),
      'ma_tb': requiredText('ma_tb'),
      'ho_ten': requiredText('ho_ten'),
      'sdt': optionalText('sdt'),
      'dia_chi': optionalText('dia_chi'),
      'ngay_gia_han': dateOnly('ngay_gia_han'),
      'so_thang': monthsValue.toInt(),
      'ngay_het_han': dateOnly('ngay_het_han'),
      'ghi_chu': optionalText('ghi_chu'),
      'updated_at': updatedAt,
      'is_deleted': rawDeleted.toInt(),
    };
  }

  static bool _isValidBillingCycle(String value) =>
      RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(value);

  static bool _isEmptySnapshotValue(Object? value) =>
      value == null || value.toString().trim().isEmpty;

  static int _compareTimestamps(Object? left, Object? right) {
    final leftDate = left is String ? DateTime.tryParse(left) : null;
    final rightDate = right is String ? DateTime.tryParse(right) : null;
    return (leftDate?.microsecondsSinceEpoch ?? 0).compareTo(
      rightDate?.microsecondsSinceEpoch ?? 0,
    );
  }

  static String? _laterTimestamp(Object? left, Object? right) {
    if (left is! String || DateTime.tryParse(left) == null) {
      return right is String && DateTime.tryParse(right) != null ? right : null;
    }
    if (right is! String || DateTime.tryParse(right) == null) return left;
    return _compareTimestamps(left, right) >= 0 ? left : right;
  }

  static Future<void> saveLocalSnapshotBackup(
    Map<String, dynamic> snapshot,
  ) async {
    final userId = currentUserId;
    final normalized = _normalizeSnapshot(snapshot);
    final contents = encodeNotebookBackup(
      normalized['so_tay'] as List<Map<String, dynamic>>,
      kyCuoc: normalized['ky_cuoc'] as List<Map<String, dynamic>>,
      giaHan: normalized['gia_han'] as List<Map<String, dynamic>>,
      nhomGhiChu:
          normalized['nhom_ghi_chu'] as List<Map<String, dynamic>>,
      ghiChu: normalized['ghi_chu'] as List<Map<String, dynamic>>,
      ownerUid: normalized['owner_uid'] as String?,
      billingCycle: normalized['billing_cycle'] as String?,
    );
    final database = await db;
    await database.insert('local_snapshot_backup', {
      'user_id': userId,
      'contents': contents,
      'updated_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<Map<String, dynamic>?> readLocalSnapshotBackup() async {
    final database = await db;
    final rows = await database.query(
      'local_snapshot_backup',
      columns: ['contents'],
      where: 'user_id = ?',
      whereArgs: [currentUserId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return parseNotebookBackup(rows.single['contents'] as String);
  }

  static Future<bool> restoreLocalSnapshotBackup() async {
    final snapshot = await readLocalSnapshotBackup();
    if (snapshot == null) return false;
    await applySnapshot(snapshot, replace: true);
    return true;
  }

  static Future<void> applySnapshot(
    Map<String, dynamic> snapshot, {
    bool replace = true,
  }) async {
    final normalized = _normalizeSnapshot(snapshot);
    final userId = currentUserId;
    final snapshotOwner = normalized['owner_uid'];
    if (snapshotOwner != null && snapshotOwner != userId) {
      throw StateError(
        'Bản sao lưu thuộc tài khoản Firebase khác. Không thể khôi phục.',
      );
    }
    final database = await db;
    final soTayRows = normalized['so_tay'] as List<Map<String, dynamic>>;
    final kyCuocByAccount = {
      for (final row in normalized['ky_cuoc'] as List<Map<String, dynamic>>)
        row['ma_tb'] as String: row,
    };
    final giaHanRows = normalized['gia_han'] as List<Map<String, dynamic>>;
    final groupRows =
        normalized['nhom_ghi_chu'] as List<Map<String, dynamic>>;
    final taskRows = normalized['ghi_chu'] as List<Map<String, dynamic>>;
    final includesTaskNotes =
        (snapshot['version'] as num?)?.toInt() == 5;
    await database.transaction((transaction) async {
      if (replace) {
        await transaction.delete(
          'so_tay_khach_hang',
          where: 'user_id = ?',
          whereArgs: [userId],
        );
        await transaction.delete(
          'khach_hang',
          where: 'user_id = ?',
          whereArgs: [userId],
        );
        await transaction.delete(
          'gia_han_khach_hang',
          where: 'user_id = ?',
          whereArgs: [userId],
        );
        if (includesTaskNotes) {
          await transaction.delete(
            'ghi_chu',
            where: 'user_id = ?',
            whereArgs: [userId],
          );
          await transaction.delete(
            'nhom_ghi_chu',
            where: 'user_id = ?',
            whereArgs: [userId],
          );
        }
      }
      final batch = transaction.batch();
      for (final notebook in soTayRows) {
        final account = notebook['ma_tb'] as String;
        final payment = kyCuocByAccount[account];
        final notebookData = <String, Object?>{
          'user_id': userId,
          'ma_tb': account,
          for (final field in const [
            'ho_ten',
            'dia_chi',
            'sdt',
            'dich_vu',
            'to_thu_goc',
            'khu_vuc',
            'hinh_thuc',
            'ghi_chu',
          ])
            field: notebook[field] ?? '',
          'latitude': notebook['lat'],
          'longitude': notebook['lng'],
          'co_thay_doi': 0,
          'updated_at': notebook['updated_at'],
        };
        final customerData = <String, Object?>{
          'user_id': userId,
          'ma_tb': account,
          for (final field in const [
            'ho_ten',
            'dia_chi',
            'sdt',
            'dich_vu',
            'to_thu_goc',
            'khu_vuc',
            'hinh_thuc',
            'ghi_chu',
          ])
            field: notebook[field] ?? '',
          'dau_ky': payment?['dau_ky'] ?? 0,
          'ton_cuoc': payment?['ton_cuoc'] ?? 0,
          'con_ton_cuoc': payment?['con_ton_cuoc'] ?? 1,
          'du_kien_chan': payment?['du_kien_chan'] ?? '',
          'trang_thai_tb': payment?['trang_thai_tb'] ?? '',
          'trang_thai': payment?['trang_thai'] ?? 0,
          'ngay_cap_nhat': payment?['ngay_cap_nhat'] ?? '',
          'gio_cap_nhat': payment?['gio_cap_nhat'] ?? '',
          'co_thay_doi': 0,
          'updated_at': payment?['updated_at'],
          'billing_cycle':
              payment?['billing_cycle'] ?? normalized['billing_cycle'],
        };
        batch.insert(
          'so_tay_khach_hang',
          notebookData,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        batch.insert(
          'khach_hang',
          customerData,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      for (final renewal in giaHanRows) {
        batch.insert('gia_han_khach_hang', {
          'id': renewal['id'],
          'user_id': userId,
          'ma_tb': renewal['ma_tb'],
          'ho_ten': renewal['ho_ten'],
          'sdt': renewal['sdt'],
          'dia_chi': renewal['dia_chi'],
          'ngay_gia_han': renewal['ngay_gia_han'],
          'so_thang': renewal['so_thang'],
          'ngay_het_han': renewal['ngay_het_han'],
          'ghi_chu': renewal['ghi_chu'],
          'updated_at': renewal['updated_at'],
          'co_thay_doi': 0,
          'is_deleted': renewal['is_deleted'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final group in groupRows) {
        batch.insert('nhom_ghi_chu', {
          'id': group['id'],
          'user_id': userId,
          'ten_nhom': group['ten_nhom'],
          'google_tasklist_id': group['google_tasklist_id'],
          'updated_at': group['updated_at'],
          'co_thay_doi': 0,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final task in taskRows) {
        batch.insert('ghi_chu', {
          ...task,
          'user_id': userId,
          'co_thay_doi': 0,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      await transaction.update(
        'so_tay_khach_hang',
        {'co_thay_doi': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      await transaction.update(
        'khach_hang',
        {'co_thay_doi': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      await transaction.update(
        'gia_han_khach_hang',
        {'co_thay_doi': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      await transaction.update(
        'nhom_ghi_chu',
        {'co_thay_doi': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      await transaction.update(
        'ghi_chu',
        {'co_thay_doi': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
    });
  }

  static Future<void> claimLegacyData(String userId) async {
    final normalizedUserId = userId.trim();
    if (normalizedUserId.isEmpty || normalizedUserId == _legacyUserId) {
      throw ArgumentError.value(userId, 'userId', 'Must be a valid user ID.');
    }
    final database = await db;
    await database.transaction((transaction) async {
      for (final table in ['so_tay_khach_hang', 'khach_hang']) {
        final legacyRows = await transaction.query(
          table,
          where: 'user_id = ?',
          whereArgs: [_legacyUserId],
        );
        for (final row in legacyRows) {
          final ownedRow = Map<String, Object?>.from(row)
            ..['user_id'] = normalizedUserId;
          await transaction.insert(
            table,
            ownedRow,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        await transaction.delete(
          table,
          where: 'user_id = ?',
          whereArgs: [_legacyUserId],
        );
      }
    });
  }

  static String cleanPhone(String raw) {
    String s = raw.trim();
    if (s.endsWith('.0')) s = s.substring(0, s.length - 2);
    s = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (s.isEmpty || s == '0') return '';
    if (!s.startsWith('0')) s = '0$s';
    return s;
  }

  static int cleanAmount(String raw, {bool inThousands = false}) {
    String s = raw.trim();
    s = s.replaceFirst(RegExp(r'\.0+$'), '');
    s = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (s.isEmpty) return 0;
    final amount = int.tryParse(s) ?? 0;
    return inThousands ? amount * 1000 : amount;
  }

  static String normalizeArea(String raw) {
    var area = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    final hyphenIndex = area.indexOf('-');
    if (hyphenIndex >= 0) {
      area = area.substring(0, hyphenIndex).trim();
    }
    area = area
        .replaceFirst(
          RegExp(
            r'(?:^|[\s,;/])(?:xã|phường|thị\s+trấn|thị\s+xã|huyện|quận|thành\s+phố|tỉnh)(?=[\s,;/]|$).*$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'[,;/]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return area.isEmpty ? 'Khác' : area;
  }

  static Map<String, String> buildAreaMapping(Iterable<String> rawAreas) {
    final cleanedByRaw = <String, String>{
      for (final raw in rawAreas) raw: normalizeArea(raw),
    };
    final uniqueAreas = cleanedByRaw.values
        .where((area) => area != 'Khác')
        .toSet()
        .toList();
    final prefixMapping = _collapseAreaPrefixes(uniqueAreas);
    final prefixAreas = prefixMapping.values.toSet();
    final suffixMapping = _removeCommonAreaSuffix(prefixAreas);
    final afterSuffix = <String>{
      for (final area in prefixAreas)
        suffixMapping[normalizeSearchText(area)] ?? area,
    };
    final finalPrefixMapping = _collapseAreaPrefixes(afterSuffix);

    final result = <String, String>{};
    for (final entry in cleanedByRaw.entries) {
      if (entry.value == 'Khác') {
        result[entry.key] = 'Khác';
        continue;
      }
      final prefixArea =
          prefixMapping[normalizeSearchText(entry.value)] ?? entry.value;
      final area = suffixMapping[normalizeSearchText(prefixArea)] ?? prefixArea;
      result[entry.key] = finalPrefixMapping[normalizeSearchText(area)] ?? area;
    }
    return result;
  }

  static Map<String, String> _collapseAreaPrefixes(Iterable<String> areas) {
    final preferredNames = <String, String>{};
    for (final area in areas) {
      final normalized = normalizeSearchText(area);
      if (normalized.isEmpty || normalized == 'khac') continue;
      final existing = preferredNames[normalized];
      if (existing == null ||
          _areaSpellingScore(area) > _areaSpellingScore(existing)) {
        preferredNames[normalized] = area;
      }
    }

    final orderedKeys = preferredNames.keys.toList()
      ..sort((a, b) {
        final wordCount = a.split(' ').length.compareTo(b.split(' ').length);
        if (wordCount != 0) return wordCount;
        final length = a.length.compareTo(b.length);
        return length != 0 ? length : a.compareTo(b);
      });
    final canonicalKeys = <String>[];
    final mapping = <String, String>{};

    for (final key in orderedKeys) {
      String? matchedKey;
      for (final shorterKey in canonicalKeys) {
        if (key == shorterKey || key.startsWith('$shorterKey ')) {
          matchedKey = shorterKey;
          break;
        }
      }
      if (matchedKey == null) {
        canonicalKeys.add(key);
        mapping[key] = preferredNames[key]!;
      } else {
        mapping[key] = mapping[matchedKey]!;
      }
    }
    return mapping;
  }

  static int _areaSpellingScore(String area) {
    return area.split('').where((character) {
      return normalizeSearchText(character) != character.toLowerCase();
    }).length;
  }

  static Map<String, String> _removeCommonAreaSuffix(Iterable<String> areas) {
    final uniqueAreas = areas.where((area) => area != 'Khác').toSet().toList();
    if (uniqueAreas.length < 3) return const {};

    final suffixCounts = <String, Set<String>>{};
    for (final area in uniqueAreas) {
      final words = normalizeSearchText(area).split(' ');
      for (var start = 1; start < words.length - 1; start++) {
        final suffix = words.sublist(start).join(' ');
        suffixCounts.putIfAbsent(suffix, () => <String>{}).add(area);
      }
    }

    final minimumMatches = (uniqueAreas.length * 0.6).ceil();
    final candidates =
        suffixCounts.entries
            .where((entry) => entry.value.length >= minimumMatches)
            .toList()
          ..sort((a, b) {
            final wordCount = b.key
                .split(' ')
                .length
                .compareTo(a.key.split(' ').length);
            if (wordCount != 0) return wordCount;
            return b.value.length.compareTo(a.value.length);
          });
    if (candidates.isEmpty) return const {};

    final suffix = candidates.first.key;
    final suffixWordCount = suffix.split(' ').length;
    final mapping = <String, String>{};
    for (final area in uniqueAreas) {
      final words = area.trim().split(RegExp(r'\s+'));
      final normalizedWords = normalizeSearchText(area).split(' ');
      if (normalizedWords.length <= suffixWordCount ||
          normalizedWords
                  .skip(normalizedWords.length - suffixWordCount)
                  .join(' ') !=
              suffix) {
        continue;
      }
      mapping[normalizeSearchText(area)] = words
          .take(words.length - suffixWordCount)
          .join(' ');
    }
    return mapping;
  }

  static String encodeNotebookBackup(
    Iterable<Map<String, dynamic>> soTay, {
    Iterable<Map<String, dynamic>> kyCuoc = const [],
    Iterable<Map<String, dynamic>> giaHan = const [],
    Iterable<Map<String, dynamic>> nhomGhiChu = const [],
    Iterable<Map<String, dynamic>> ghiChu = const [],
    bool pretty = false,
    String? ownerUid,
    String? billingCycle,
  }) {
    final snapshot = _normalizeSnapshot({
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 5,
      'owner_uid': ownerUid ?? _currentUserId,
      'billing_cycle': billingCycle,
      'exported_at': DateTime.now().toIso8601String(),
      'so_tay': soTay.toList(),
      'ky_cuoc': kyCuoc.toList(),
      'gia_han': giaHan.toList(),
      'nhom_ghi_chu': nhomGhiChu.toList(),
      'ghi_chu': ghiChu.toList(),
    });
    if (pretty) return const JsonEncoder.withIndent('  ').convert(snapshot);
    return jsonEncode(snapshot);
  }

  static Map<String, dynamic> parseNotebookBackup(String contents) {
    final decoded = jsonDecode(contents);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Định dạng file sao lưu không được hỗ trợ.');
    }
    return _normalizeSnapshot(decoded);
  }

  static List<Map<String, dynamic>> findMissingFrequentCustomers({
    required Iterable<Map<String, dynamic>> customers,
    required Set<String> importedAccounts,
  }) {
    const frequentMethods = {'TT', 'IN HÓA ĐƠN', 'HD'};
    final missingCustomers = customers.where((customer) {
      final maTb = customer['ma_tb'].toString();
      final method = (customer['hinh_thuc'] ?? '')
          .toString()
          .trim()
          .toUpperCase();
      return frequentMethods.contains(method) &&
          !importedAccounts.contains(maTb);
    }).toList();
    missingCustomers.sort(
      (a, b) => (a['ho_ten'] ?? '').toString().compareTo(
        (b['ho_ten'] ?? '').toString(),
      ),
    );
    return missingCustomers;
  }

  static int _findImportHeaderRow(List<List<String>> rows) {
    for (var index = 0; index < rows.length && index < 10; index++) {
      final normalized = normalizeSearchText(rows[index].join(' '));
      if (normalized.contains('so thue bao') ||
          normalized.contains('ma account')) {
        return index;
      }
    }
    return -1;
  }

  static int _findAccountColumn(List<String> headers) {
    return headers.indexWhere((header) {
      final normalized = normalizeSearchText(header);
      return normalized.contains('so thue bao') ||
          normalized.contains('ma account');
    });
  }

  static List<int> findImportableSheetIndexes(List<List<List<String>>> sheets) {
    final indexes = <int>[];
    for (var index = 0; index < sheets.length; index++) {
      final rows = sheets[index];
      if (rows.length < 2) continue;
      final headerRow = _findImportHeaderRow(rows);
      if (headerRow < 0 || _findAccountColumn(rows[headerRow]) < 0) {
        continue;
      }
      indexes.add(index);
    }
    return indexes;
  }

  static Set<String> _accountIdsInSheets(List<List<List<String>>> sheets) {
    final accounts = <String>{};
    for (final sheet in sheets) {
      if (sheet.length < 2) continue;
      final headerRow = _findImportHeaderRow(sheet);
      if (headerRow < 0) continue;
      final accountColumn = _findAccountColumn(sheet[headerRow]);
      if (accountColumn < 0) continue;
      for (final row in sheet.skip(headerRow + 1)) {
        if (row.length <= accountColumn) continue;
        final account = row[accountColumn].trim();
        final normalized = normalizeSearchText(account);
        if (account.isEmpty ||
            normalized == 'so thue bao' ||
            normalized == 'ma account') {
          continue;
        }
        accounts.add(account);
      }
    }
    return accounts;
  }

  static Future<ImportPreview> previewImportRowsList(
    List<List<List<String>>> sheets, {
    required bool isTonCuocFile,
    bool notebookOnly = false,
  }) async {
    final accounts = _accountIdsInSheets(sheets);
    final database = await db;
    final userId = currentUserId;
    final existingRows = await database.query(
      notebookOnly ? 'so_tay_khach_hang' : 'khach_hang',
      columns: notebookOnly
          ? ['ma_tb']
          : ['ma_tb', 'trang_thai', 'con_ton_cuoc'],
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    final existingAccounts = {
      for (final row in existingRows) row['ma_tb'].toString(): row,
    };
    final newAccounts = accounts.difference(existingAccounts.keys.toSet());
    var hiddenAccounts = 0;
    if (isTonCuocFile && !notebookOnly && accounts.isNotEmpty) {
      for (final entry in existingAccounts.entries) {
        if (accounts.contains(entry.key)) continue;
        final status = (entry.value['trang_thai'] as num?)?.toInt() ?? 0;
        final isStillVisible =
            (entry.value['con_ton_cuoc'] as num?)?.toInt() != 0;
        if (isStillVisible && status != 1 && status != 3) {
          hiddenAccounts++;
        }
      }
    }
    return ImportPreview(
      totalAccounts: accounts.length,
      newAccounts: newAccounts.length,
      hiddenAccounts: hiddenAccounts,
    );
  }

  // isTonCuocFile selects the daily arrears import behavior.
  // notebookOnly updates the permanent notebook without touching current bills.
  static Future<ImportResult> importRowsList(
    List<List<List<String>>> sheets, {
    required bool isTonCuocFile,
    bool notebookOnly = false,
    bool updateCurrentForAllSheets = false,
    bool amountsInThousands = false,
  }) async {
    final userId = currentUserId;
    final database = await db;
    final now = DateTime.now();
    final importedAt = now.toIso8601String();
    final billingCycle = '${now.year}-${now.month.toString().padLeft(2, '0')}';

    final soTayRows = await database.query(
      'so_tay_khach_hang',
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    final Map<String, Map<String, dynamic>> soTayMap = {
      for (var r in soTayRows)
        r['ma_tb'].toString(): Map<String, dynamic>.from(r),
    };

    final currentRows = await database.query(
      'khach_hang',
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    final Map<String, Map<String, dynamic>> currentMap = {
      for (var r in currentRows)
        r['ma_tb'].toString(): Map<String, dynamic>.from(r),
    };

    final rawAreas = <String>[];
    final areaColumnBySheet = <int, int>{};
    for (var sheetIndex = 0; sheetIndex < sheets.length; sheetIndex++) {
      final rows = sheets[sheetIndex];
      var headerRowIndex = -1;
      for (
        var rowIndex = 0;
        rowIndex < rows.length && rowIndex < 10;
        rowIndex++
      ) {
        final line = normalizeSearchText(rows[rowIndex].join(' '));
        if (line.contains('so thue bao') || line.contains('ma account')) {
          headerRowIndex = rowIndex;
          break;
        }
      }
      if (headerRowIndex < 0) continue;

      final headers = rows[headerRowIndex]
          .map((value) => value.trim())
          .toList();
      final areaColumn = headers.indexWhere(
        (header) => normalizeSearchText(header) == 'to thu',
      );
      areaColumnBySheet[sheetIndex] = areaColumn;
      if (areaColumn < 0) continue;

      for (
        var rowIndex = headerRowIndex + 1;
        rowIndex < rows.length;
        rowIndex++
      ) {
        final row = rows[rowIndex];
        if (row.length <= areaColumn) continue;
        final rawArea = row[areaColumn].trim();
        if (rawArea.isNotEmpty) rawAreas.add(rawArea);
      }
    }
    final areaMapping = buildAreaMapping(rawAreas);

    final importedAccounts = <String>{};
    var hasImportSheetWithAccountColumn = false;

    for (int sIdx = 0; sIdx < sheets.length; sIdx++) {
      final rows = sheets[sIdx];
      if (rows.length < 2) continue;

      final headerRowIdx = _findImportHeaderRow(rows);
      if (headerRowIdx == -1) continue;

      final headers = rows[headerRowIdx].map((e) => e.trim()).toList();
      int findColumn(bool Function(String header) matches) =>
          headers.indexWhere((header) => matches(normalizeSearchText(header)));
      final idxMa = _findAccountColumn(headers);
      int idxTen = findColumn(
        (header) =>
            header.contains('ho va ten') ||
            header.contains('ten khach hang') ||
            header == 'ten',
      );
      int idxDiaChi = findColumn((header) => header.contains('dia chi'));
      int idxSdt = findColumn(
        (header) =>
            header.contains('so dien thoai') ||
            header == 'sdt' ||
            header == 'so dt' ||
            header == 'phone',
      );
      int idxDichVu = findColumn((header) => header.contains('dich vu'));
      int idxTrangThaiTb = findColumn(
        (header) => header.contains('trang thai'),
      );
      int idxDauKy = findColumn((header) => header.contains('dau ky'));
      int idxTonCuoc = findColumn(
        (header) => header.contains('ton cuoc') || header.contains('tien cuoc'),
      );
      int idxToThu = areaColumnBySheet[sIdx] ?? -1;
      int idxChan = findColumn((header) => header.contains('du kien chan'));
      int idxHinhThuc = findColumn((header) => header.contains('hinh thuc'));
      int idxGhiChu = findColumn((header) => header.contains('ghi chu'));
      int idxCot1 = headers.indexWhere((h) => h == '1');

      if (idxMa == -1) continue;

      final batch = database.batch();
      final isCurrentSheet =
          updateCurrentForAllSheets || sIdx == sheets.length - 1;
      if (isCurrentSheet) hasImportSheetWithAccountColumn = true;

      for (int i = headerRowIdx + 1; i < rows.length; i++) {
        final r = rows[i];
        if (r.length <= idxMa) continue;
        String maTb = r[idxMa].trim();
        final normalizedAccount = normalizeSearchText(maTb);
        if (maTb.isEmpty ||
            normalizedAccount == 'so thue bao' ||
            normalizedAccount == 'ma account') {
          continue;
        }

        if (isCurrentSheet || notebookOnly) {
          importedAccounts.add(maTb);
        }

        final oldSoTay = soTayMap[maTb];
        final oldCurrent = currentMap[maTb];

        String hoTen =
            idxTen != -1 && r.length > idxTen && r[idxTen].trim().isNotEmpty
            ? r[idxTen].trim()
            : (oldCurrent?['ho_ten'] ?? oldSoTay?['ho_ten'] ?? '');
        String diaChi =
            idxDiaChi != -1 &&
                r.length > idxDiaChi &&
                r[idxDiaChi].trim().isNotEmpty
            ? r[idxDiaChi].trim()
            : (oldCurrent?['dia_chi'] ?? oldSoTay?['dia_chi'] ?? '');
        String sdtRaw = idxSdt != -1 && r.length > idxSdt ? r[idxSdt] : '';
        String sdt = cleanPhone(sdtRaw);
        if (sdt.isEmpty) {
          sdt = oldCurrent?['sdt'] ?? oldSoTay?['sdt'] ?? '';
        }

        String dichVu =
            idxDichVu != -1 &&
                r.length > idxDichVu &&
                r[idxDichVu].trim().isNotEmpty
            ? r[idxDichVu].trim()
            : (oldCurrent?['dich_vu'] ?? oldSoTay?['dich_vu'] ?? '');
        String trangThaiTb =
            idxTrangThaiTb != -1 &&
                r.length > idxTrangThaiTb &&
                r[idxTrangThaiTb].trim().isNotEmpty
            ? r[idxTrangThaiTb].trim()
            : (oldCurrent?['trang_thai_tb'] ?? '');
        String toThuGoc =
            idxToThu != -1 && r.length > idxToThu && r[idxToThu].isNotEmpty
            ? r[idxToThu].trim()
            : (oldCurrent?['to_thu_goc'] ?? oldSoTay?['to_thu_goc'] ?? '');
        String khuVuc = areaMapping[toThuGoc] ?? normalizeArea(toThuGoc);

        final rawDauKy = idxDauKy != -1 && r.length > idxDauKy
            ? r[idxDauKy].trim()
            : '';
        final oldDauKy = oldCurrent?['dau_ky'];
        final int dauKy = rawDauKy.isNotEmpty
            ? cleanAmount(rawDauKy, inThousands: amountsInThousands)
            : oldDauKy is num
            ? oldDauKy.toInt()
            : 0;
        final rawTonCuoc = idxTonCuoc != -1 && r.length > idxTonCuoc
            ? r[idxTonCuoc].trim()
            : '';
        final oldTonCuoc = oldCurrent?['ton_cuoc'];
        final int tonCuoc = rawTonCuoc.isNotEmpty
            ? cleanAmount(rawTonCuoc, inThousands: amountsInThousands)
            : oldTonCuoc is num
            ? oldTonCuoc.toInt()
            : 0;

        String duKienChan = (oldCurrent?['du_kien_chan'] ?? '')
            .toString()
            .trim();
        if (idxChan != -1 &&
            r.length > idxChan &&
            r[idxChan].trim().isNotEmpty) {
          duKienChan = r[idxChan].trim().replaceAll('.0', '');
        }

        // Khôi phục Hình thức & Ghi chú từ Sổ tay vĩnh viễn
        String hinhThuc =
            oldCurrent?['hinh_thuc'] ?? oldSoTay?['hinh_thuc'] ?? '';
        String ghiChu = oldCurrent?['ghi_chu'] ?? oldSoTay?['ghi_chu'] ?? '';

        if (idxHinhThuc != -1 && r.length > idxHinhThuc) {
          String htMoi = r[idxHinhThuc].trim();
          if (htMoi.isNotEmpty && !htMoi.contains('ERROR')) {
            hinhThuc = htMoi.toUpperCase();
          }
        }

        if (idxGhiChu != -1 && r.length > idxGhiChu) {
          String gcMoi = r[idxGhiChu].trim();
          if (gcMoi.isNotEmpty && !gcMoi.contains('ERROR')) {
            if (idxHinhThuc == -1) {
              String upper = gcMoi.toUpperCase();
              if ([
                'CK',
                'TT',
                'TTT',
                'HD',
                'IN HÓA ĐƠN',
                'ACCOUNT MỚI',
              ].contains(upper)) {
                hinhThuc = upper;
              } else if (upper.startsWith('TT ')) {
                hinhThuc = 'TT';
                ghiChu = gcMoi.substring(3).trim();
              } else if (upper.startsWith('CK ')) {
                hinhThuc = 'CK';
                ghiChu = gcMoi.substring(3).trim();
              } else {
                ghiChu = gcMoi;
              }
            } else {
              ghiChu = gcMoi;
            }
          }
        }

        // Lưu vào Sổ tay vĩnh viễn nếu thuê bao có Hình thức hoặc Ghi chú
        if (notebookOnly ||
            isCurrentSheet ||
            hinhThuc.isNotEmpty ||
            ghiChu.isNotEmpty ||
            oldSoTay != null) {
          final soTayRecord = {
            'user_id': userId,
            'ma_tb': maTb,
            'ho_ten': hoTen,
            'dia_chi': diaChi,
            'sdt': sdt,
            'dich_vu': dichVu,
            'to_thu_goc': toThuGoc,
            'khu_vuc': khuVuc,
            'hinh_thuc': hinhThuc,
            'ghi_chu': ghiChu,
            'latitude': oldSoTay?['latitude'],
            'longitude': oldSoTay?['longitude'],
            'co_thay_doi': 1,
            'updated_at': importedAt,
          };
          soTayMap[maTb] = soTayRecord;
          batch.insert(
            'so_tay_khach_hang',
            soTayRecord,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // Xử lý cột '1' theo đúng logic cũ của bạn
        int trangThai = oldCurrent?['trang_thai'] ?? 0;
        String ngayCapNhat = oldCurrent?['ngay_cap_nhat'] ?? '';
        String gioCapNhat = oldCurrent?['gio_cap_nhat'] ?? '';

        if (idxCot1 != -1 && r.length > idxCot1) {
          String c1 = r[idxCot1].trim().toLowerCase();
          if (c1.contains('gạch')) {
            trangThai = 3; // Đã gạch chưa thu
          }
        }

        // All selected sheets update current accounts when the caller requests it.
        if (isCurrentSheet && !notebookOnly) {
          final khRecord = {
            'user_id': userId,
            'ma_tb': maTb,
            'ho_ten': hoTen,
            'dia_chi': diaChi,
            'sdt': sdt,
            'dich_vu': dichVu,
            'to_thu_goc': toThuGoc,
            'khu_vuc': khuVuc,
            'hinh_thuc': hinhThuc,
            'ghi_chu': ghiChu,
            'dau_ky': dauKy,
            'ton_cuoc': tonCuoc,
            'du_kien_chan': duKienChan,
            'trang_thai_tb': trangThaiTb,
            'trang_thai': trangThai,
            'ngay_cap_nhat': ngayCapNhat,
            'gio_cap_nhat': gioCapNhat,
            'con_ton_cuoc': 1,
            'co_thay_doi': 1,
            'updated_at': importedAt,
            'billing_cycle': billingCycle,
          };
          currentMap[maTb] = khRecord;
          batch.insert(
            'khach_hang',
            khRecord,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }

      await batch.commit(noResult: true);
    }

    // Nếu là nạp file TỒN CƯỚC hàng ngày:
    // Những thuê bao không còn nằm trong file Tồn cước nghĩa là đã thu/tự thanh toán xong trên hệ thống
    // -> Ẩn khỏi danh sách tồn cước (ngoại trừ các thuê bao bạn đang đánh dấu trong ngày hoặc "Gạch chưa thu")
    if (isTonCuocFile && !notebookOnly && importedAccounts.isNotEmpty) {
      final allCurrent = await database.query(
        'khach_hang',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final batchClean = database.batch();
      for (var row in allCurrent) {
        String ma = row['ma_tb'].toString();
        int st = (row['trang_thai'] as int?) ?? 0;
        if (!importedAccounts.contains(ma)) {
          if (st == 1 || st == 3) continue;
          batchClean.update(
            'khach_hang',
            {'con_ton_cuoc': 0, 'co_thay_doi': 1, 'updated_at': importedAt},
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [userId, ma],
          );
        }
      }
      await batchClean.commit(noResult: true);
    }

    if (!isTonCuocFile && !notebookOnly && importedAccounts.isNotEmpty) {
      await database.update(
        'khach_hang',
        {
          'billing_cycle': billingCycle,
          'co_thay_doi': 1,
          'updated_at': importedAt,
        },
        where: 'user_id = ?',
        whereArgs: [userId],
      );
    }

    final missingFrequentCustomers =
        !isTonCuocFile && !notebookOnly && hasImportSheetWithAccountColumn
        ? findMissingFrequentCustomers(
            customers: soTayMap.values,
            importedAccounts: importedAccounts,
          )
        : <Map<String, dynamic>>[];

    return ImportResult(
      processedCount: importedAccounts.length,
      missingFrequentCustomers: missingFrequentCustomers,
      importedAccounts: Set<String>.from(importedAccounts),
    );
  }
}
