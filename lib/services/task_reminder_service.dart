import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

class TaskReminderService {
  TaskReminderService._();

  static final TaskReminderService instance = TaskReminderService._();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  Future<void>? _initialization;
  Future<void>? _permissionRequest;
  bool _permissionsGranted = false;
  static bool _timeZoneDatabaseInitialized = false;

  static void initializeTimeZoneDatabase() {
    if (_timeZoneDatabaseInitialized) return;
    tz_data.initializeTimeZones();
    _timeZoneDatabaseInitialized = true;
  }

  static String normalizeTimeZoneId(String identifier) =>
      identifier == 'Asia/Saigon' ? 'Asia/Ho_Chi_Minh' : identifier;

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    initializeTimeZoneDatabase();
    final timezone = await FlutterTimezone.getLocalTimezone();
    final identifier = normalizeTimeZoneId(timezone.identifier);
    tz.setLocalLocation(tz.getLocation(identifier));
    await _notifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(),
      ),
    );
  }

  Future<void> reconcile(Iterable<Map<String, dynamic>> tasks) async {
    await initialize();
    for (final task in tasks) {
      await syncTask(task);
    }
  }

  Future<void> syncTask(Map<String, dynamic> task) async {
    await initialize();
    final notificationId = _notificationId(task['id'] as String);
    final date = (task['ngay_hen'] as String?) ?? '';
    final time = (task['gio_hen'] as String?) ?? '';
    final isDone = (task['is_done'] as num?)?.toInt() == 1;
    final isDeleted = (task['is_deleted'] as num?)?.toInt() == 1;
    if (date.isEmpty || time.isEmpty || isDone || isDeleted) {
      await _notifications.cancel(id: notificationId);
      return;
    }

    final dateParts = date.split('-').map(int.parse).toList();
    final timeParts = time.split(':').map(int.parse).toList();
    final scheduledAt = tz.TZDateTime(
      tz.local,
      dateParts[0],
      dateParts[1],
      dateParts[2],
      timeParts[0],
      timeParts[1],
    );
    if (!scheduledAt.isAfter(tz.TZDateTime.now(tz.local))) {
      await _notifications.cancel(id: notificationId);
      return;
    }

    await _ensurePermissions();
    await _notifications.zonedSchedule(
      id: notificationId,
      title: task['tieu_de'] as String,
      body: (task['noi_dung'] as String?)?.trim().isNotEmpty == true
          ? (task['noi_dung'] as String).trim()
          : 'Đến giờ công việc đã hẹn.',
      scheduledDate: scheduledAt,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'task_reminders',
          'Nhắc việc',
          channelDescription: 'Nhắc giờ cho ghi chú và công việc',
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: task['id'] as String,
    );
  }

  Future<void> _ensurePermissions() async {
    if (_permissionsGranted) return;
    try {
      await (_permissionRequest ??= _requestPermissions());
      _permissionsGranted = true;
    } on Exception {
      _permissionRequest = null;
      rethrow;
    }
  }

  Future<void> _requestPermissions() async {
    final android = _notifications.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final notificationsAllowed =
        await android?.requestNotificationsPermission() ?? true;
    if (!notificationsAllowed) {
      throw StateError('Chưa được cấp quyền gửi thông báo.');
    }
    final exactAlarmsAllowed =
        await android?.requestExactAlarmsPermission() ?? true;
    if (!exactAlarmsAllowed) {
      throw StateError('Chưa được cấp quyền đặt lịch nhắc chính xác.');
    }
  }

  Future<void> cancelTask(String taskId) async {
    await initialize();
    await _notifications.cancel(id: _notificationId(taskId));
  }

  int _notificationId(String taskId) => taskId.codeUnits.fold<int>(
    0,
    (hash, codeUnit) => (hash * 31 + codeUnit) & 0x7fffffff,
  );
}
