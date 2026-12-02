import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'db_helper.dart';

class TaskNotesService {
  TaskNotesService._();

  static final TaskNotesService instance = TaskNotesService._();
  static const defaultGroupName = 'Công việc chung';

  Future<List<Map<String, dynamic>>> getGroups() async {
    final database = await DbHelper.db;
    return database.query(
      'nhom_ghi_chu',
      where: 'user_id = ?',
      whereArgs: [DbHelper.currentUserId],
      orderBy: 'ten_nhom COLLATE NOCASE ASC',
    );
  }

  Future<Map<String, dynamic>> ensureDefaultGroup() async {
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final groups = await database.query(
      'nhom_ghi_chu',
      where: 'user_id = ?',
      whereArgs: [userId],
      orderBy: 'updated_at ASC',
      limit: 1,
    );
    if (groups.isNotEmpty) return groups.single;

    final group = {
      'id': _newId('group'),
      'user_id': userId,
      'ten_nhom': defaultGroupName,
      'google_tasklist_id': '',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
      'co_thay_doi': 1,
    };
    await database.insert('nhom_ghi_chu', group);
    return group;
  }

  Future<Map<String, dynamic>> createGroup(String name) async {
    final normalizedName = name.trim();
    if (normalizedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Tên nhóm không được để trống.');
    }

    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final existing = await database.query(
      'nhom_ghi_chu',
      columns: ['id'],
      where: 'user_id = ? AND ten_nhom = ? COLLATE NOCASE',
      whereArgs: [userId, normalizedName],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      throw StateError('Nhóm "$normalizedName" đã tồn tại.');
    }

    final group = {
      'id': _newId('group'),
      'user_id': userId,
      'ten_nhom': normalizedName,
      'google_tasklist_id': '',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
      'co_thay_doi': 1,
    };
    await database.insert('nhom_ghi_chu', group);
    return group;
  }

  Future<List<Map<String, dynamic>>> getTasks({String? groupId}) async {
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    return database.query(
      'ghi_chu',
      where: groupId == null
          ? 'user_id = ? AND is_deleted = 0'
          : 'user_id = ? AND is_deleted = 0 AND nhom_id = ?',
      whereArgs: groupId == null ? [userId] : [userId, groupId],
      orderBy:
          "is_done ASC, is_starred DESC, "
          "CASE WHEN ngay_hen = '' THEN 1 ELSE 0 END ASC, "
          'ngay_hen ASC, gio_hen ASC, updated_at DESC',
    );
  }

  Future<List<Map<String, dynamic>>> getTasksForSync() async {
    final database = await DbHelper.db;
    return database.query(
      'ghi_chu',
      where: 'user_id = ?',
      whereArgs: [DbHelper.currentUserId],
    );
  }

  Future<List<Map<String, dynamic>>> getPendingGoogleTasks() async {
    final database = await DbHelper.db;
    return database.query(
      'ghi_chu',
      where:
          'user_id = ? AND (sync_status = 2 OR '
          '(sync_google = 1 AND sync_status = 1))',
      whereArgs: [DbHelper.currentUserId],
      orderBy: 'updated_at ASC',
    );
  }

  Future<int> pendingGoogleTaskCount() async {
    final database = await DbHelper.db;
    final rows = await database.rawQuery(
      'SELECT COUNT(*) AS count FROM ghi_chu '
      'WHERE user_id = ? AND sync_status != 0',
      [DbHelper.currentUserId],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<bool> isKnownCustomer(String account) async {
    final normalizedAccount = account.trim();
    if (normalizedAccount.isEmpty) return false;
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    final rows = await database.rawQuery(
      'SELECT 1 FROM khach_hang WHERE user_id = ? AND ma_tb = ? '
      'UNION SELECT 1 FROM so_tay_khach_hang '
      'WHERE user_id = ? AND ma_tb = ? LIMIT 1',
      [userId, normalizedAccount, userId, normalizedAccount],
    );
    return rows.isNotEmpty;
  }

  Future<void> saveTask({
    String? id,
    required String groupId,
    required String title,
    String details = '',
    String dueDate = '',
    String dueTime = '',
    String linkedAccount = '',
    bool isDone = false,
    bool isStarred = false,
    required bool syncGoogle,
  }) async {
    final normalizedTitle = title.trim();
    if (normalizedTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Tiêu đề là bắt buộc.');
    }
    final normalizedDate = _validateDate(dueDate);
    final normalizedTime = _validateTime(dueTime);
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final groups = await database.query(
      'nhom_ghi_chu',
      columns: ['id'],
      where: 'user_id = ? AND id = ?',
      whereArgs: [userId, groupId],
      limit: 1,
    );
    if (groups.isEmpty) throw StateError('Không tìm thấy nhóm công việc.');

    final existingRows = id == null
        ? const <Map<String, Object?>>[]
        : await database.query(
            'ghi_chu',
            where: 'user_id = ? AND id = ? AND is_deleted = 0',
            whereArgs: [userId, id],
            limit: 1,
          );
    if (id != null && existingRows.isEmpty) {
      throw StateError('Không tìm thấy ghi chú cần cập nhật.');
    }
    final existing = existingRows.isEmpty ? null : existingRows.single;
    final googleTaskId = (existing?['google_task_id'] ?? '').toString();
    final previousSyncStatus = (existing?['sync_status'] as num?)?.toInt() ?? 0;
    final syncStatus = syncGoogle
        ? 1
        : googleTaskId.isNotEmpty
        ? 2
        : previousSyncStatus == 2
        ? 2
        : 0;
    final now = DateTime.now().toUtc().toIso8601String();

    await database.insert('ghi_chu', {
      'id': id ?? _newId('note'),
      'user_id': userId,
      'nhom_id': groupId,
      'tieu_de': normalizedTitle,
      'noi_dung': details.trim(),
      'ngay_hen': normalizedDate,
      'gio_hen': normalizedTime,
      'is_done': isDone ? 1 : 0,
      'is_starred': isStarred ? 1 : 0,
      'ma_tb_lien_ket': linkedAccount.trim(),
      'sync_google': syncGoogle ? 1 : 0,
      'google_task_id': googleTaskId,
      'google_tasklist_id': existing?['google_tasklist_id'] ?? '',
      'sync_status': syncStatus,
      'is_deleted': 0,
      'updated_at': now,
      'co_thay_doi': 1,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> setDone(String id, bool isDone) async {
    await _updateTask(id, {'is_done': isDone ? 1 : 0});
  }

  Future<void> setStarred(String id, bool isStarred) async {
    await _updateTask(id, {'is_starred': isStarred ? 1 : 0});
  }

  Future<void> _updateTask(String id, Map<String, Object?> changes) async {
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    final rows = await database.query(
      'ghi_chu',
      where: 'user_id = ? AND id = ? AND is_deleted = 0',
      whereArgs: [userId, id],
      limit: 1,
    );
    if (rows.isEmpty) throw StateError('Không tìm thấy ghi chú cần cập nhật.');
    final row = rows.single;
    final currentStatus = (row['sync_status'] as num?)?.toInt() ?? 0;
    final syncGoogle = (row['sync_google'] as num?)?.toInt() == 1;
    final syncStatus = syncGoogle
        ? 1
        : currentStatus == 2
        ? 2
        : 0;
    await database.update(
      'ghi_chu',
      {
        ...changes,
        'sync_status': syncStatus,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'co_thay_doi': 1,
      },
      where: 'user_id = ? AND id = ?',
      whereArgs: [userId, id],
    );
  }

  Future<void> deleteTask(String id) async {
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    final rows = await database.query(
      'ghi_chu',
      where: 'user_id = ? AND id = ? AND is_deleted = 0',
      whereArgs: [userId, id],
      limit: 1,
    );
    if (rows.isEmpty) throw StateError('Không tìm thấy ghi chú cần xóa.');
    final row = rows.single;
    final googleTaskId = (row['google_task_id'] ?? '').toString();
    final syncStatus = googleTaskId.isNotEmpty ? 2 : 0;
    await database.update(
      'ghi_chu',
      {
        'is_deleted': 1,
        'sync_status': syncStatus,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'co_thay_doi': 1,
      },
      where: 'user_id = ? AND id = ?',
      whereArgs: [userId, id],
    );
  }

  Future<void> setGroupGoogleTaskListId(
    String groupId,
    String taskListId,
  ) async {
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    final updated = await database.update(
      'nhom_ghi_chu',
      {
        'google_tasklist_id': taskListId,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'co_thay_doi': 1,
      },
      where: 'user_id = ? AND id = ?',
      whereArgs: [userId, groupId],
    );
    if (updated == 0) throw StateError('Không tìm thấy nhóm công việc.');
  }

  Future<String> addRemoteGroup({
    required String name,
    required String taskListId,
    required String updatedAt,
  }) async {
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    final existing = await database.query(
      'nhom_ghi_chu',
      columns: ['id'],
      where: 'user_id = ? AND google_tasklist_id = ?',
      whereArgs: [userId, taskListId],
      limit: 1,
    );
    if (existing.isNotEmpty) return existing.single['id'] as String;

    final id = _newId('google-group');
    await database.insert('nhom_ghi_chu', {
      'id': id,
      'user_id': userId,
      'ten_nhom': name,
      'google_tasklist_id': taskListId,
      'updated_at': updatedAt,
      'co_thay_doi': 1,
    });
    return id;
  }

  Future<Map<String, dynamic>?> findTaskByGoogleId(
    String taskListId,
    String googleTaskId,
  ) async {
    final database = await DbHelper.db;
    final rows = await database.query(
      'ghi_chu',
      where: 'user_id = ? AND google_task_id = ? AND google_tasklist_id = ?',
      whereArgs: [DbHelper.currentUserId, googleTaskId, taskListId],
      limit: 1,
    );
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.single);
  }

  Future<void> saveRemoteTask({
    String? localId,
    required String groupId,
    required String taskListId,
    required String googleTaskId,
    required String title,
    required String details,
    required String dueDate,
    required String dueTime,
    required bool isDone,
    required String updatedAt,
  }) async {
    final database = await DbHelper.db;
    final userId = DbHelper.currentUserId;
    final existingRows = localId == null
        ? const <Map<String, Object?>>[]
        : await database.query(
            'ghi_chu',
            where: 'user_id = ? AND id = ?',
            whereArgs: [userId, localId],
            limit: 1,
          );
    final existing = existingRows.isEmpty ? null : existingRows.single;
    await database.insert('ghi_chu', {
      'id': localId ?? _newId('note'),
      'user_id': userId,
      'nhom_id': groupId,
      'tieu_de': title,
      'noi_dung': details,
      'ngay_hen': dueDate,
      'gio_hen': dueTime,
      'is_done': isDone ? 1 : 0,
      'is_starred': existing?['is_starred'] ?? 0,
      'ma_tb_lien_ket': existing?['ma_tb_lien_ket'] ?? '',
      'sync_google': 1,
      'google_task_id': googleTaskId,
      'google_tasklist_id': taskListId,
      'sync_status': 0,
      'is_deleted': 0,
      'updated_at': updatedAt,
      'co_thay_doi': 1,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> markRemoteTaskDeleted(
    Map<String, dynamic> task, {
    required String updatedAt,
  }) async {
    await (await DbHelper.db).update(
      'ghi_chu',
      {
        'is_deleted': 1,
        'sync_status': 0,
        'google_task_id': '',
        'google_tasklist_id': '',
        'updated_at': updatedAt,
        'co_thay_doi': 1,
      },
      where: 'user_id = ? AND id = ?',
      whereArgs: [DbHelper.currentUserId, task['id']],
    );
  }

  Future<void> markTaskSynced({
    required String id,
    required String googleTaskId,
    required String taskListId,
    String? updatedAt,
  }) async {
    final database = await DbHelper.db;
    final updated = await database.update(
      'ghi_chu',
      {
        'google_task_id': googleTaskId,
        'google_tasklist_id': taskListId,
        'sync_status': 0,
        'updated_at': ?updatedAt,
      },
      where: 'user_id = ? AND id = ?',
      whereArgs: [DbHelper.currentUserId, id],
    );
    if (updated == 0) throw StateError('Không tìm thấy công việc đã đồng bộ.');
  }

  Future<void> markTaskDeletionSynced(String id) async {
    final database = await DbHelper.db;
    final updated = await database.update(
      'ghi_chu',
      {'google_task_id': '', 'google_tasklist_id': '', 'sync_status': 0},
      where: 'user_id = ? AND id = ?',
      whereArgs: [DbHelper.currentUserId, id],
    );
    if (updated == 0) {
      throw StateError('Không tìm thấy công việc đã xóa cần đồng bộ.');
    }
  }

  Future<bool> isKnownGroup(String groupId) async {
    final database = await DbHelper.db;
    final rows = await database.query(
      'nhom_ghi_chu',
      columns: ['id'],
      where: 'user_id = ? AND id = ?',
      whereArgs: [DbHelper.currentUserId, groupId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  static String _validateDate(String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return '';
    final parsed = DateTime.tryParse(normalized);
    if (parsed == null ||
        '${parsed.year.toString().padLeft(4, '0')}-'
                '${parsed.month.toString().padLeft(2, '0')}-'
                '${parsed.day.toString().padLeft(2, '0')}' !=
            normalized) {
      throw ArgumentError.value(value, 'dueDate', 'Ngày hẹn không hợp lệ.');
    }
    return normalized;
  }

  static String _validateTime(String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return '';
    final match = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').firstMatch(normalized);
    if (match == null) {
      throw ArgumentError.value(value, 'dueTime', 'Giờ hẹn không hợp lệ.');
    }
    return normalized;
  }

  static String _newId(String prefix) {
    final entropy = Random.secure().nextInt(1 << 32).toRadixString(16);
    return '$prefix-${DateTime.now().toUtc().microsecondsSinceEpoch}-$entropy';
  }
}
