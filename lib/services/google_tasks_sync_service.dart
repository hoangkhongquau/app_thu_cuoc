import 'package:googleapis/tasks/v1.dart' as tasks;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'db_helper.dart';
import 'google_account_service.dart';
import 'task_notes_service.dart';

class GoogleTasksSyncResult {
  const GoogleTasksSyncResult({
    required this.pushed,
    required this.pulled,
    required this.deleted,
  });

  final int pushed;
  final int pulled;
  final int deleted;
}

class GoogleTasksSyncService {
  GoogleTasksSyncService._();

  static final GoogleTasksSyncService instance = GoogleTasksSyncService._();

  final TaskNotesService _notes = TaskNotesService.instance;

  Future<bool> isLinked() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getBool(_linkKey) ?? false;
  }

  String get _linkKey => 'google_tasks_linked_${DbHelper.currentUserId}';

  Future<GoogleTasksSyncResult> sync() async {
    final account = await GoogleAccountService.instance.signInForTasks();
    if (account == null) {
      throw StateError('Đã hủy cấp quyền đồng bộ Google Tasks.');
    }
    final authentication = await account.authentication;
    final accessToken = authentication.accessToken;
    if (accessToken == null || accessToken.isEmpty) {
      throw StateError('Không nhận được quyền truy cập Google Tasks.');
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_linkKey, true);

    final client = _GoogleAuthClient(
      http.Client(),
      accessToken,
    );
    try {
      final api = tasks.TasksApi(client);
      final taskLists = await _listTaskLists(api);
      await _ensureGroupMappings(api, taskLists);
      final pushed = await _pushPendingTasks(api);
      final pullResult = await _pullTasks(api);
      return GoogleTasksSyncResult(
        pushed: pushed,
        pulled: pullResult.$1,
        deleted: pullResult.$2,
      );
    } finally {
      client.close();
    }
  }

  Future<List<tasks.TaskList>> _listTaskLists(tasks.TasksApi api) async {
    final result = <tasks.TaskList>[];
    String? pageToken;
    do {
      final page = await api.tasklists.list(
        maxResults: 100,
        pageToken: pageToken,
      );
      result.addAll(page.items ?? const <tasks.TaskList>[]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return result;
  }

  Future<void> _ensureGroupMappings(
    tasks.TasksApi api,
    List<tasks.TaskList> remoteLists,
  ) async {
    var localGroups = await _notes.getGroups();
    final remoteIdByLocalGroup = <String, String>{
      for (final group in localGroups)
        if ((group['google_tasklist_id'] as String).isNotEmpty)
          group['google_tasklist_id'] as String: group['id'] as String,
    };

    for (final remoteList in remoteLists) {
      final remoteId = remoteList.id;
      if (remoteId == null || remoteId.isEmpty) continue;
      if (remoteIdByLocalGroup.containsKey(remoteId)) continue;
      final groupId = await _notes.addRemoteGroup(
        name: remoteList.title?.trim().isNotEmpty == true
            ? remoteList.title!.trim()
            : 'Google Tasks',
        taskListId: remoteId,
        updatedAt: _updatedAt(remoteList.updated),
      );
      remoteIdByLocalGroup[remoteId] = groupId;
    }

    localGroups = await _notes.getGroups();
    for (final group in localGroups) {
      final groupId = group['id'] as String;
      if ((group['google_tasklist_id'] as String).isNotEmpty) continue;
      final title = (group['ten_nhom'] as String).trim();
      final match = remoteLists.where((list) => list.title == title);
      final matchedList = match.isEmpty ? null : match.first;
      final remoteList =
          matchedList ??
          await api.tasklists.insert(tasks.TaskList()..title = title);
      final remoteId = remoteList.id;
      if (remoteId == null || remoteId.isEmpty) {
        throw StateError('Google Tasks không trả về mã danh sách công việc.');
      }
      await _notes.setGroupGoogleTaskListId(groupId, remoteId);
      remoteIdByLocalGroup[remoteId] = groupId;
    }
  }

  Future<int> _pushPendingTasks(tasks.TasksApi api) async {
    var pushed = 0;
    final groups = await _notes.getGroups();
    final groupById = {for (final group in groups) group['id']: group};
    final pendingTasks = await _notes.getPendingGoogleTasks();
    for (final task in pendingTasks) {
      final localId = task['id'] as String;
      final status = (task['sync_status'] as num).toInt();
      final googleTaskId = task['google_task_id'] as String;
      final taskListId = task['google_tasklist_id'] as String;

      if (status == 2) {
        if (googleTaskId.isNotEmpty && taskListId.isNotEmpty) {
          await api.tasks.delete(taskListId, googleTaskId);
        }
        await _notes.markTaskDeletionSynced(localId);
        pushed++;
        continue;
      }
      if (status != 1 || (task['sync_google'] as num).toInt() != 1) continue;

      final group = groupById[task['nhom_id']];
      final mappedTaskListId = group?['google_tasklist_id'] as String?;
      if (mappedTaskListId == null || mappedTaskListId.isEmpty) {
        throw StateError('Nhóm công việc chưa được liên kết với Google Tasks.');
      }
      final request = _toGoogleTask(task);
      final taskWasMoved =
          googleTaskId.isNotEmpty && taskListId != mappedTaskListId;
      if (taskWasMoved) {
        await api.tasks.delete(taskListId, googleTaskId);
      }
      final result = googleTaskId.isEmpty || taskWasMoved
          ? await api.tasks.insert(request, mappedTaskListId)
          : await api.tasks.patch(request, mappedTaskListId, googleTaskId);
      final resultId = result.id;
      if (resultId == null || resultId.isEmpty) {
        throw StateError('Google Tasks không trả về mã công việc.');
      }
      await _notes.markTaskSynced(
        id: localId,
        googleTaskId: resultId,
        taskListId: mappedTaskListId,
        updatedAt: _updatedAt(result.updated),
      );
      pushed++;
    }
    return pushed;
  }

  Future<(int, int)> _pullTasks(tasks.TasksApi api) async {
    final groups = await _notes.getGroups();
    var pulled = 0;
    var deleted = 0;
    for (final group in groups) {
      final taskListId = group['google_tasklist_id'] as String;
      if (taskListId.isEmpty) continue;
      String? pageToken;
      do {
        final page = await api.tasks.list(
          taskListId,
          maxResults: 100,
          pageToken: pageToken,
          showCompleted: true,
          showDeleted: true,
          showHidden: true,
        );
        for (final remoteTask in page.items ?? const <tasks.Task>[]) {
          final remoteId = remoteTask.id;
          if (remoteId == null || remoteId.isEmpty) continue;
          final local = await _notes.findTaskByGoogleId(taskListId, remoteId);
          if (remoteTask.deleted == true) {
            if (local != null &&
                (local['sync_status'] as num).toInt() == 0 &&
                _isRemoteNewer(remoteTask.updated, local['updated_at'])) {
              await _notes.markRemoteTaskDeleted(
                local,
                updatedAt: _updatedAt(remoteTask.updated),
              );
              deleted++;
            }
            continue;
          }
          if (local != null && (local['sync_status'] as num).toInt() != 0) {
            continue;
          }
          if (local != null &&
              !_isRemoteNewer(remoteTask.updated, local['updated_at'])) {
            continue;
          }
          final parsedTitle = _parseTitle(remoteTask.title ?? '');
          final dueDate = _dateOnly(remoteTask.due);
          await _notes.saveRemoteTask(
            localId: local?['id'] as String?,
            groupId: group['id'] as String,
            taskListId: taskListId,
            googleTaskId: remoteId,
            title: parsedTitle.$1,
            details: remoteTask.notes ?? '',
            dueDate: dueDate,
            dueTime: parsedTitle.$2,
            isDone: remoteTask.status == 'completed',
            updatedAt: _updatedAt(remoteTask.updated),
          );
          pulled++;
        }
        pageToken = page.nextPageToken;
      } while (pageToken != null);
    }
    return (pulled, deleted);
  }

  tasks.Task _toGoogleTask(Map<String, dynamic> task) {
    final time = task['gio_hen'] as String;
    final title = task['tieu_de'] as String;
    final dueDate = task['ngay_hen'] as String;
    final request = tasks.Task()
      ..title = time.isEmpty ? title : '[$time] $title'
      ..notes = (task['noi_dung'] as String).isEmpty
          ? null
          : task['noi_dung'] as String
      ..status = (task['is_done'] as num).toInt() == 1
          ? 'completed'
          : 'needsAction';
    if (dueDate.isNotEmpty) {
      final parts = dueDate.split('-').map(int.parse).toList();
      request.due = DateTime.utc(parts[0], parts[1], parts[2]).toIso8601String();
    }
    return request;
  }

  (String, String) _parseTitle(String title) {
    final match = RegExp(r'^\[([01]\d|2[0-3]):([0-5]\d)\]\s+').firstMatch(title);
    if (match == null) return (title, '');
    return (title.substring(match.end), match.group(0)!.substring(1, 6));
  }

  String _dateOnly(String? due) {
    if (due == null || due.isEmpty) return '';
    final match = RegExp(r'^(\d{4}-\d{2}-\d{2})').firstMatch(due);
    return match?.group(1) ?? '';
  }

  String _updatedAt(String? updated) =>
      DateTime.tryParse(updated ?? '')?.toUtc().toIso8601String() ??
      DateTime.now().toUtc().toIso8601String();

  bool _isRemoteNewer(String? remoteUpdatedAt, Object? localUpdatedAt) {
    final remote = DateTime.tryParse(remoteUpdatedAt ?? '');
    final local = localUpdatedAt is String
        ? DateTime.tryParse(localUpdatedAt)
        : null;
    return remote != null &&
        (local == null || remote.isAfter(local) || remote.isAtSameMomentAs(local));
  }
}

class _GoogleAuthClient extends http.BaseClient {
  _GoogleAuthClient(this._inner, this._accessToken);

  final http.Client _inner;
  final String _accessToken;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['Authorization'] = 'Bearer $_accessToken';
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
