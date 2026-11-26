import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'search_normalizer.dart';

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
      '(SELECT COUNT(*) FROM so_tay_khach_hang WHERE user_id = ?) AS cnt',
      [normalizedUserId, normalizedUserId],
    );
    return Sqflite.firstIntValue(counts) != 0;
  }

  static Future<void> assignQuickMethod({
    required String account,
    required String method,
  }) async {
    final userId = currentUserId;
    final database = await db;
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
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  static Future<Database> get db async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    _db = await openDatabase(
      p.join(dbPath, 'thu_cuoc_lang_co.db'),
      version: 6,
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
            PRIMARY KEY (user_id, ma_tb)
          )
        ''');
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

  static Future<void> restoreNotebookCustomers(
    Iterable<Map<String, dynamic>> customers,
  ) async {
    final userId = currentUserId;
    final database = await db;
    await database.transaction((transaction) async {
      final batch = transaction.batch();
      for (final customer in customers) {
        final maTb = customer['ma_tb'] as String;
        batch.insert('so_tay_khach_hang', {
          'user_id': userId,
          'ma_tb': maTb,
          'khu_vuc': customer['khu_vuc'],
          'hinh_thuc': customer['hinh_thuc'],
          'ghi_chu': customer['ghi_chu'],
          'latitude': customer['latitude'],
          'longitude': customer['longitude'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        batch.update(
          'khach_hang',
          {'hinh_thuc': customer['hinh_thuc'], 'ghi_chu': customer['ghi_chu']},
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: [userId, maTb],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  static Future<void> applySyncedNotebookRecords(
    Iterable<Map<String, dynamic>> customers, {
    required bool merge,
  }) async {
    final userId = currentUserId;
    final database = await db;
    await database.transaction((transaction) async {
      if (!merge) {
        await transaction.delete(
          'so_tay_khach_hang',
          where: 'user_id = ?',
          whereArgs: [userId],
        );
      }

      final batch = transaction.batch();
      for (final customer in customers) {
        final account = (customer['ma_tb'] ?? '').toString().trim();
        if (account.isEmpty) continue;
        const synchronizedFields = [
          'ho_ten',
          'dia_chi',
          'sdt',
          'dich_vu',
          'to_thu_goc',
          'khu_vuc',
          'hinh_thuc',
          'ghi_chu',
          'latitude',
          'longitude',
        ];
        final incomingFields = <String, Object?>{
          for (final field in synchronizedFields)
            if (customer.containsKey(field))
              field:
                  customer[field] ??
                  (field == 'latitude' || field == 'longitude' ? null : ''),
        };
        final notebookRecord = {
          'user_id': userId,
          'ma_tb': account,
          'co_thay_doi': 0,
          ...incomingFields,
        };
        final currentFields = Map<String, Object?>.fromEntries(
          incomingFields.entries.where(
            (entry) => entry.key != 'latitude' && entry.key != 'longitude',
          ),
        );
        if (merge) {
          batch.insert('so_tay_khach_hang', {
            'user_id': userId,
            'ma_tb': account,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          batch.update(
            'so_tay_khach_hang',
            {...incomingFields, 'co_thay_doi': 0},
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [userId, account],
          );
        } else {
          batch.insert(
            'so_tay_khach_hang',
            notebookRecord,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        if (currentFields.isNotEmpty) {
          batch.update(
            'khach_hang',
            {...currentFields, 'co_thay_doi': 0},
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [userId, account],
          );
        }
      }
      await batch.commit(noResult: true);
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

  static int cleanAmount(String raw) {
    String s = raw.trim();
    if (s.endsWith('.0')) s = s.substring(0, s.length - 2);
    s = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (s.isEmpty) return 0;
    int val = int.tryParse(s) ?? 0;
    if (val > 0 && val < 2000) val = val * 1000;
    return val;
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

  static String encodeNotebookBackup(Iterable<Map<String, dynamic>> customers) {
    final records = customers.map((customer) {
      final maTb = (customer['ma_tb'] ?? '').toString().trim();
      final area = customer['khu_vuc'];
      final latitude = customer['latitude'];
      final longitude = customer['longitude'];
      if (maTb.isEmpty) {
        throw const FormatException('Sổ tay có thuê bao thiếu mã account.');
      }
      if (area != null && area is! String) {
        throw FormatException('Khu vực không hợp lệ: $maTb.');
      }
      if ((latitude == null) != (longitude == null) ||
          (latitude != null &&
              (latitude is! num ||
                  longitude is! num ||
                  latitude < -90 ||
                  latitude > 90 ||
                  longitude < -180 ||
                  longitude > 180))) {
        throw FormatException('Tọa độ GPS không hợp lệ: $maTb.');
      }
      return {
        'ma_tb': maTb,
        'khu_vuc': area ?? '',
        'hinh_thuc': (customer['hinh_thuc'] ?? '').toString(),
        'ghi_chu': (customer['ghi_chu'] ?? '').toString(),
        'lat': latitude,
        'lng': longitude,
      };
    }).toList();

    return const JsonEncoder.withIndent('  ').convert({
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 2,
      'exported_at': DateTime.now().toIso8601String(),
      'customers': records,
    });
  }

  static List<Map<String, dynamic>> parseNotebookBackup(String contents) {
    final decoded = jsonDecode(contents);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'app_thu_cuoc_notebook_backup' ||
        (decoded['version'] != 1 && decoded['version'] != 2) ||
        decoded['customers'] is! List) {
      throw const FormatException('Định dạng file sao lưu không được hỗ trợ.');
    }

    final accounts = <String>{};
    final customers = <Map<String, dynamic>>[];
    for (final entry in decoded['customers'] as List) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Bản ghi khách hàng không hợp lệ.');
      }
      final rawMaTb = entry['ma_tb'];
      if (rawMaTb is! String || rawMaTb.trim().isEmpty) {
        throw const FormatException('Có bản ghi thiếu mã account.');
      }
      final maTb = rawMaTb.trim();
      if (!accounts.add(maTb)) {
        throw FormatException('Mã account bị trùng trong file: $maTb.');
      }

      final hinhThuc = entry['hinh_thuc'];
      final ghiChu = entry['ghi_chu'];
      final area = entry['khu_vuc'];
      if ((hinhThuc != null && hinhThuc is! String) ||
          (ghiChu != null && ghiChu is! String) ||
          (area != null && area is! String)) {
        throw FormatException(
          'Khu vực, hình thức hoặc ghi chú không hợp lệ: $maTb.',
        );
      }
      final latitude = entry['lat'];
      final longitude = entry['lng'];
      if ((latitude == null) != (longitude == null) ||
          (latitude != null &&
              (latitude is! num ||
                  longitude is! num ||
                  latitude < -90 ||
                  latitude > 90 ||
                  longitude < -180 ||
                  longitude > 180))) {
        throw FormatException('Tọa độ GPS không hợp lệ: $maTb.');
      }

      customers.add({
        'ma_tb': maTb,
        'khu_vuc': area ?? '',
        'hinh_thuc': hinhThuc ?? '',
        'ghi_chu': ghiChu ?? '',
        'latitude': latitude?.toDouble(),
        'longitude': longitude?.toDouble(),
      });
    }
    return customers;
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

  // Nạp dữ liệu vào CSDL với 2 chế độ:
  // isTonCuocFile = false -> Nạp file Đầu kỳ / Học sổ tay từ file cũ
  // isTonCuocFile = true  -> Nạp file Tồn cước hàng ngày (Loại bỏ thuê bao đã tự TT/đã thu trên hệ thống)
  static Future<ImportResult> importRowsList(
    List<List<List<String>>> sheets, {
    required bool isTonCuocFile,
  }) async {
    final userId = currentUserId;
    final database = await db;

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
        final line = rows[rowIndex].join(' ').toLowerCase();
        if (line.contains('số thuê bao') || line.contains('mã account')) {
          headerRowIndex = rowIndex;
          break;
        }
      }
      if (headerRowIndex < 0) continue;

      final headers = rows[headerRowIndex]
          .map((value) => value.trim())
          .toList();
      final areaColumn = headers.indexWhere((header) => header == 'Tổ thu');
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

    int totalProcessed = 0;
    Set<String> accountsInLastSheet = {};
    bool hasLastSheetWithAccountColumn = false;

    for (int sIdx = 0; sIdx < sheets.length; sIdx++) {
      final rows = sheets[sIdx];
      if (rows.length < 2) continue;

      // Tìm dòng tiêu đề (có thể nằm ở dòng 0 hoặc dòng 1-3 nếu file Excel có tiêu đề phụ)
      int headerRowIdx = -1;
      for (int rIdx = 0; rIdx < rows.length && rIdx < 10; rIdx++) {
        final lineStr = rows[rIdx].join(' ').toLowerCase();
        if (lineStr.contains('số thuê bao') || lineStr.contains('mã account')) {
          headerRowIdx = rIdx;
          break;
        }
      }
      if (headerRowIdx == -1) continue;

      final headers = rows[headerRowIdx].map((e) => e.trim()).toList();
      int idxMa = headers.indexWhere(
        (h) => h.contains('Số thuê bao') || h.contains('Mã Account'),
      );
      int idxTen = headers.indexWhere((h) => h.contains('Họ và tên'));
      int idxDiaChi = headers.indexWhere((h) => h.contains('Địa chỉ'));
      int idxSdt = headers.indexWhere((h) => h.contains('Số điện thoại'));
      int idxDichVu = headers.indexWhere((h) => h == 'Dịch vụ');
      int idxTrangThaiTb = headers.indexWhere(
        (h) => h.toLowerCase().contains('trạng thái'),
      );
      int idxDauKy = headers.indexWhere((h) => h.contains('Đầu kỳ'));
      int idxTonCuoc = headers.indexWhere((h) => h.contains('Tồn cước'));
      int idxToThu = areaColumnBySheet[sIdx] ?? -1;
      int idxChan = headers.indexWhere((h) => h.contains('Dự kiến chặn'));
      int idxHinhThuc = headers.indexWhere((h) => h.contains('Hinh Thuc'));
      int idxGhiChu = headers.indexWhere(
        (h) => h.contains('Ghi Chu') || h.contains('Ghi chú'),
      );
      int idxCot1 = headers.indexWhere((h) => h == '1');

      if (idxMa == -1) continue;

      final batch = database.batch();
      final bool isLastSheet = (sIdx == sheets.length - 1);
      if (isLastSheet) hasLastSheetWithAccountColumn = true;

      for (int i = headerRowIdx + 1; i < rows.length; i++) {
        final r = rows[i];
        if (r.length <= idxMa) continue;
        String maTb = r[idxMa].trim();
        if (maTb.isEmpty || maTb.toLowerCase() == 'số thuê bao') continue;

        if (isLastSheet) {
          accountsInLastSheet.add(maTb);
        }

        final oldSoTay = soTayMap[maTb];
        final oldCurrent = currentMap[maTb];

        String hoTen = idxTen != -1 && r.length > idxTen && r[idxTen].isNotEmpty
            ? r[idxTen].trim()
            : (oldCurrent?['ho_ten'] ?? oldSoTay?['ho_ten'] ?? '');
        String diaChi =
            idxDiaChi != -1 && r.length > idxDiaChi && r[idxDiaChi].isNotEmpty
            ? r[idxDiaChi].trim()
            : (oldCurrent?['dia_chi'] ?? oldSoTay?['dia_chi'] ?? '');
        String sdtRaw = idxSdt != -1 && r.length > idxSdt ? r[idxSdt] : '';
        String sdt = cleanPhone(sdtRaw);
        if (sdt.isEmpty) {
          sdt = oldCurrent?['sdt'] ?? oldSoTay?['sdt'] ?? '';
        }

        String dichVu =
            idxDichVu != -1 && r.length > idxDichVu && r[idxDichVu].isNotEmpty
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

        int dauKy = idxDauKy != -1 && r.length > idxDauKy
            ? cleanAmount(r[idxDauKy])
            : (oldCurrent?['dau_ky'] ?? 0);
        int tonCuoc = idxTonCuoc != -1 && r.length > idxTonCuoc
            ? cleanAmount(r[idxTonCuoc])
            : 0;

        String duKienChan = '';
        if (idxChan != -1 && r.length > idxChan) {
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
        if (hinhThuc.isNotEmpty || ghiChu.isNotEmpty || oldSoTay != null) {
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

        // Chỉ cập nhật vào bảng khach_hang đang thu ở sheet cuối cùng (hoặc file 1 sheet)
        if (isLastSheet) {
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
          };
          currentMap[maTb] = khRecord;
          batch.insert(
            'khach_hang',
            khRecord,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          totalProcessed++;
        }
      }

      await batch.commit(noResult: true);
    }

    // Nếu là nạp file TỒN CƯỚC hàng ngày:
    // Những thuê bao không còn nằm trong file Tồn cước nghĩa là đã thu/tự thanh toán xong trên hệ thống
    // -> Ẩn khỏi danh sách tồn cước (ngoại trừ các thuê bao bạn đang đánh dấu trong ngày hoặc "Gạch chưa thu")
    if (isTonCuocFile && accountsInLastSheet.isNotEmpty) {
      final allCurrent = await database.query(
        'khach_hang',
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final batchClean = database.batch();
      for (var row in allCurrent) {
        String ma = row['ma_tb'].toString();
        int st = (row['trang_thai'] as int?) ?? 0;
        if (!accountsInLastSheet.contains(ma)) {
          if (st == 1 || st == 3) continue;
          // Nếu chưa thu (st == 0) mà biến mất khỏi file tồn cước -> Đánh dấu con_ton_cuoc = 0 để loại ra
          if (st == 0) {
            batchClean.delete(
              'khach_hang',
              where: 'user_id = ? AND ma_tb = ?',
              whereArgs: [userId, ma],
            );
          } else {
            batchClean.update(
              'khach_hang',
              {'con_ton_cuoc': 0},
              where: 'user_id = ? AND ma_tb = ?',
              whereArgs: [userId, ma],
            );
          }
        }
      }
      await batchClean.commit(noResult: true);
    }

    final missingFrequentCustomers =
        !isTonCuocFile && hasLastSheetWithAccountColumn
        ? findMissingFrequentCustomers(
            customers: soTayMap.values,
            importedAccounts: accountsInLastSheet,
          )
        : <Map<String, dynamic>>[];

    return ImportResult(
      processedCount: totalProcessed,
      missingFrequentCustomers: missingFrequentCustomers,
      importedAccounts: Set<String>.from(accountsInLastSheet),
    );
  }
}
