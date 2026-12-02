import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:table_calendar/table_calendar.dart';

import '../services/google_tasks_sync_service.dart';
import '../services/task_notes_service.dart';
import '../services/task_reminder_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_motion.dart';

class TaskNotesScreen extends StatefulWidget {
  const TaskNotesScreen({
    required this.onOpenCustomer,
    required this.onPendingCountChanged,
    required this.onSyncStateChanged,
    super.key,
  });

  final ValueChanged<String> onOpenCustomer;
  final ValueChanged<int> onPendingCountChanged;
  final ValueChanged<bool> onSyncStateChanged;

  @override
  TaskNotesScreenState createState() => TaskNotesScreenState();
}

class TaskNotesScreenState extends State<TaskNotesScreen> {
  final _notes = TaskNotesService.instance;
  final _tasksSync = GoogleTasksSyncService.instance;
  List<Map<String, dynamic>> _groups = [];
  List<Map<String, dynamic>> _tasks = [];
  String? _selectedGroupId;
  DateTime _focusedDay = DateTime.now();
  DateTime? _selectedDay;
  CalendarFormat _calendarFormat = CalendarFormat.week;
  String _filter = 'all';
  bool _dateFilterEnabled = false;
  bool _isLoading = true;
  bool _isSyncing = false;
  bool _isGoogleTasksLinked = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await _notes.ensureDefaultGroup();
      final groups = await _notes.getGroups();
      final tasks = await _notes.getTasks();
      final allTasks = await _notes.getTasksForSync();
      final pendingCount = await _notes.pendingGoogleTaskCount();
      final isLinked = await _tasksSync.isLinked();
      String? reminderError;
      try {
        await TaskReminderService.instance.reconcile(allTasks);
      } on Exception catch (error) {
        reminderError = error.toString();
      }
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _tasks = tasks;
        _isGoogleTasksLinked = isLinked;
        _isLoading = false;
        _loadError = null;
      });
      widget.onPendingCountChanged(pendingCount);
      if (reminderError != null) {
        _showMessage('Không thể đặt một số nhắc giờ: $reminderError');
      }
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = error.toString();
      });
    }
  }

  Future<void> _refresh({bool reconcileReminders = true}) async {
    final groups = await _notes.getGroups();
    final tasks = await _notes.getTasks();
    final allTasks = await _notes.getTasksForSync();
    final pendingCount = await _notes.pendingGoogleTaskCount();
    if (reconcileReminders) {
      if (mounted) {
        setState(() {
          _groups = groups;
          _tasks = tasks;
          if (_selectedGroupId != null &&
              !groups.any((group) => group['id'] == _selectedGroupId)) {
            _selectedGroupId = null;
          }
        });
      }
      widget.onPendingCountChanged(pendingCount);
      try {
        await TaskReminderService.instance.reconcile(allTasks);
      } on Exception catch (error) {
        _showMessage('Không thể cập nhật nhắc giờ: $error');
      }
    } else {
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _tasks = tasks;
        if (_selectedGroupId != null &&
            !groups.any((group) => group['id'] == _selectedGroupId)) {
          _selectedGroupId = null;
        }
      });
      widget.onPendingCountChanged(pendingCount);
    }
  }

  Future<void> addTask() => _editTask();

  Future<void> syncNow() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    widget.onSyncStateChanged(true);
    try {
      final result = await _tasksSync.sync();
      await _refresh();
      if (!mounted) return;
      setState(() => _isGoogleTasksLinked = true);
      _showMessage(
        'Đồng bộ hoàn tất: ${result.pushed} đẩy lên, '
        '${result.pulled} nhận về, ${result.deleted} đã xóa.',
      );
    } on Exception catch (error) {
      _showMessage('Không thể đồng bộ Google Tasks: $error');
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
        widget.onSyncStateChanged(false);
      }
    }
  }

  Future<void> _editTask({Map<String, dynamic>? task}) async {
    if (_groups.isEmpty) await _load();
    if (!mounted || _groups.isEmpty) return;
    final result = await showModalBottomSheet<_TaskEditorResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _TaskEditorSheet(
        groups: _groups,
        initialTask: task,
        initialGroupId: _selectedGroupId ?? _groups.first['id'] as String,
        syncGoogleDefault: _isGoogleTasksLinked,
      ),
    );
    if (result == null || !mounted) return;
    try {
      await _notes.saveTask(
        id: task?['id'] as String?,
        groupId: result.groupId,
        title: result.title,
        details: result.details,
        dueDate: result.dueDate,
        dueTime: result.dueTime,
        linkedAccount: result.linkedAccount,
        isDone: task?['is_done'] == 1,
        isStarred: task?['is_starred'] == 1,
        syncGoogle: result.syncGoogle,
      );
      await _refresh();
      _showMessage('Đã lưu công việc.');
    } on Exception catch (error) {
      _showMessage(
        'Đã lưu công việc nhưng có lỗi khi cập nhật nhắc giờ: $error',
      );
    }
  }

  Future<void> _createGroup() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Tạo nhóm công việc'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Tên nhóm',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Tạo nhóm'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final group = await _notes.createGroup(name);
      await _refresh();
      if (mounted) setState(() => _selectedGroupId = group['id'] as String);
    } on Exception catch (error) {
      _showMessage('Không thể tạo nhóm: $error');
    }
  }

  Future<void> _setDone(Map<String, dynamic> task, bool done) async {
    try {
      await _notes.setDone(task['id'] as String, done);
      await _refresh();
    } on Exception catch (error) {
      _showMessage('Không thể cập nhật công việc: $error');
    }
  }

  Future<void> _setStarred(Map<String, dynamic> task, bool starred) async {
    try {
      await _notes.setStarred(task['id'] as String, starred);
      await _refresh(reconcileReminders: false);
    } on Exception catch (error) {
      _showMessage('Không thể cập nhật mức ưu tiên: $error');
    }
  }

  Future<void> _deleteTask(Map<String, dynamic> task) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa công việc?'),
        content: Text('“${task['tieu_de']}” sẽ bị xóa khỏi danh sách.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _notes.deleteTask(task['id'] as String);
      await TaskReminderService.instance.cancelTask(task['id'] as String);
      await _refresh(reconcileReminders: false);
    } on Exception catch (error) {
      _showMessage('Không thể xóa công việc: $error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  List<Map<String, dynamic>> get _visibleTasks {
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final filtered = _tasks.where((task) {
      if (_selectedGroupId != null && task['nhom_id'] != _selectedGroupId) {
        return false;
      }
      final isDone = (task['is_done'] as num).toInt() == 1;
      final date = task['ngay_hen'] as String;
      switch (_filter) {
        case 'today':
          if (isDone || date != today) return false;
          break;
        case 'overdue':
          if (isDone || !_isOverdue(task, now)) return false;
          break;
        case 'upcoming':
          if (isDone || date.isEmpty || date.compareTo(today) <= 0) {
            return false;
          }
          break;
        case 'notes':
          if (isDone || date.isNotEmpty) return false;
          break;
        case 'done':
          if (!isDone) return false;
          break;
      }
      if (_dateFilterEnabled &&
          _selectedDay != null &&
          date != DateFormat('yyyy-MM-dd').format(_selectedDay!)) {
        return false;
      }
      return true;
    }).toList();
    return filtered;
  }

  bool _isOverdue(Map<String, dynamic> task, DateTime now) {
    if ((task['is_done'] as num).toInt() == 1) return false;
    final date = task['ngay_hen'] as String;
    if (date.isEmpty) return false;
    final time = task['gio_hen'] as String;
    final due = DateTime.tryParse(
      time.isEmpty ? '${date}T23:59' : '${date}T$time',
    );
    return due != null && due.isBefore(now);
  }

  int get _overdueCount =>
      _tasks.where((task) => _isOverdue(task, DateTime.now())).length;

  Map<DateTime, List<Map<String, dynamic>>> get _eventsByDay {
    final events = <DateTime, List<Map<String, dynamic>>>{};
    for (final task in _tasks) {
      final date = DateTime.tryParse(task['ngay_hen'] as String);
      if (date == null || (task['is_done'] as num).toInt() == 1) continue;
      final key = DateTime(date.year, date.month, date.day);
      events.putIfAbsent(key, () => []).add(task);
    }
    return events;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline,
                color: AppColors.warning,
                size: 36,
              ),
              const SizedBox(height: 12),
              Text(_loadError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Thử lại')),
            ],
          ),
        ),
      );
    }
    final tasks = _visibleTasks;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 120),
        children: [
          _buildGroupSelector(),
          const SizedBox(height: 10),
          _buildCalendar(),
          const SizedBox(height: 8),
          _buildFilters(),
          const SizedBox(height: 8),
          if (tasks.isEmpty)
            _buildEmptyState()
          else
            for (var index = 0; index < tasks.length; index++)
              StaggeredSlideIn(
                key: ValueKey(tasks[index]['id']),
                index: index,
                child: _buildTaskCard(tasks[index]),
              ),
        ],
      ),
    );
  }

  Widget _buildGroupSelector() {
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          _groupChip(
            label: 'Tất cả',
            selected: _selectedGroupId == null,
            onTap: () => setState(() => _selectedGroupId = null),
          ),
          for (final group in _groups)
            _groupChip(
              label: group['ten_nhom'] as String,
              selected: group['id'] == _selectedGroupId,
              onTap: () =>
                  setState(() => _selectedGroupId = group['id'] as String),
            ),
          ActionChip(
            avatar: const Icon(Icons.add, size: 17),
            label: const Text('Tạo nhóm'),
            onPressed: _createGroup,
          ),
        ],
      ),
    );
  }

  Widget _groupChip({
    required String label,
    required bool selected,
    VoidCallback? onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) {
          if (onTap != null) onTap();
        },
        selectedColor: AppColors.primaryLight,
        labelStyle: TextStyle(
          color: selected ? AppColors.primary : AppColors.textSecondary,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
        side: BorderSide(
          color: selected ? AppColors.primaryLight : AppColors.border,
        ),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildCalendar() {
    final events = _eventsByDay;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: TableCalendar<Map<String, dynamic>>(
        firstDay: DateTime(2020),
        lastDay: DateTime(2040),
        focusedDay: _focusedDay,
        calendarFormat: _calendarFormat,
        startingDayOfWeek: StartingDayOfWeek.monday,
        selectedDayPredicate: (day) =>
            _selectedDay != null && isSameDay(_selectedDay, day),
        eventLoader: (day) =>
            events[DateTime(day.year, day.month, day.day)] ?? const [],
        onDaySelected: (selectedDay, focusedDay) {
          setState(() {
            _selectedDay = selectedDay;
            _focusedDay = focusedDay;
            _dateFilterEnabled = true;
          });
        },
        onPageChanged: (focusedDay) => _focusedDay = focusedDay,
        onFormatChanged: (format) => setState(() => _calendarFormat = format),
        calendarStyle: const CalendarStyle(
          outsideDaysVisible: false,
          selectedDecoration: BoxDecoration(
            color: AppColors.primary,
            shape: BoxShape.circle,
          ),
          todayDecoration: BoxDecoration(
            color: AppColors.primaryLight,
            shape: BoxShape.circle,
          ),
          todayTextStyle: TextStyle(
            color: AppColors.primary,
            fontWeight: FontWeight.w800,
          ),
          markerDecoration: BoxDecoration(
            color: AppColors.primary,
            shape: BoxShape.circle,
          ),
          markersMaxCount: 3,
          cellMargin: EdgeInsets.all(4),
        ),
        headerStyle: HeaderStyle(
          titleCentered: true,
          formatButtonVisible: true,
          formatButtonShowsNext: false,
          formatButtonDecoration: BoxDecoration(
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(8),
          ),
          formatButtonTextStyle: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
          ),
          titleTextStyle: const TextStyle(
            color: AppColors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w800,
          ),
          leftChevronIcon: const Icon(Icons.chevron_left, size: 20),
          rightChevronIcon: const Icon(Icons.chevron_right, size: 20),
        ),
        daysOfWeekStyle: const DaysOfWeekStyle(
          weekdayStyle: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
          weekendStyle: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildFilters() {
    final options = [
      ('all', 'Tất cả'),
      ('today', 'Hôm nay'),
      ('overdue', 'Quá hạn ($_overdueCount)'),
      ('upcoming', 'Sắp tới'),
      ('notes', 'Ghi chú thường'),
      ('done', 'Đã xong'),
    ];
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final option in options)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(option.$2),
                selected: _filter == option.$1,
                onSelected: (_) {
                  setState(() {
                    _filter = option.$1;
                    if (option.$1 == 'all') _dateFilterEnabled = false;
                  });
                },
                selectedColor: AppColors.primaryLight,
                labelStyle: TextStyle(
                  color: _filter == option.$1
                      ? AppColors.primary
                      : AppColors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      margin: const EdgeInsets.only(top: 18),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.checklist_rounded,
            color: AppColors.primary,
            size: 36,
          ),
          const SizedBox(height: 8),
          const Text(
            'Chưa có công việc phù hợp',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          const Text(
            'Thêm việc cần nhớ hoặc ghi chú để xem tại đây.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: addTask,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Thêm việc'),
          ),
        ],
      ),
    );
  }

  Widget _buildTaskCard(Map<String, dynamic> task) {
    final done = (task['is_done'] as num).toInt() == 1;
    final starred = (task['is_starred'] as num).toInt() == 1;
    final date = task['ngay_hen'] as String;
    final time = task['gio_hen'] as String;
    final group = _groups.where((item) => item['id'] == task['nhom_id']);
    final groupName = group.isEmpty ? 'Nhóm đã xóa' : group.first['ten_nhom'];
    final linkedAccount = (task['ma_tb_lien_ket'] as String).trim();
    final synced =
        (task['sync_google'] as num).toInt() == 1 &&
        (task['sync_status'] as num).toInt() == 0;
    final overdue = _isOverdue(task, DateTime.now());
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 34, height: 38),
            tooltip: done ? 'Đánh dấu chưa xong' : 'Đánh dấu hoàn thành',
            onPressed: () => _setDone(task, !done),
            icon: Icon(
              done ? Icons.check_circle : Icons.radio_button_unchecked,
              color: done ? AppColors.success : AppColors.textSecondary,
              size: 23,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: InkWell(
              onTap: () => _editTask(task: task),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task['tieu_de'] as String,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        decoration: done ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    if ((task['noi_dung'] as String).trim().isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        task['noi_dung'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ],
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        if (date.isNotEmpty)
                          _label(
                            _dueLabel(date, time, overdue),
                            overdue
                                ? const Color(0xFFFFE8E8)
                                : AppColors.primaryLight,
                            overdue ? AppColors.warning : AppColors.primary,
                          ),
                        _label(
                          groupName as String,
                          const Color(0xFFF1F5F9),
                          AppColors.textSecondary,
                        ),
                        if (linkedAccount.isNotEmpty)
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            avatar: const Icon(Icons.person_outline, size: 13),
                            label: Text(
                              linkedAccount,
                              style: const TextStyle(fontSize: 10),
                            ),
                            onPressed: () =>
                                widget.onOpenCustomer(linkedAccount),
                          ),
                        if (task['sync_google'] == 1)
                          _label(
                            synced ? 'Google Tasks' : 'Chờ đồng bộ',
                            synced
                                ? const Color(0xFFE7F5EC)
                                : const Color(0xFFFFF3E0),
                            synced ? AppColors.success : AppColors.warning,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            tooltip: 'Tùy chọn công việc',
            onSelected: (value) {
              if (value == 'edit') _editTask(task: task);
              if (value == 'delete') _deleteTask(task);
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'edit', child: Text('Sửa')),
              PopupMenuItem(value: 'delete', child: Text('Xóa')),
            ],
            icon: const Icon(Icons.more_vert, size: 19),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 30, height: 38),
            tooltip: starred ? 'Bỏ gắn sao' : 'Gắn sao ưu tiên',
            onPressed: () => _setStarred(task, !starred),
            icon: Icon(
              starred ? Icons.star_rounded : Icons.star_border_rounded,
              color: starred ? AppColors.warning : AppColors.textSecondary,
              size: 21,
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String text, Color background, Color foreground) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: foreground,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  String _dueLabel(String date, String time, bool overdue) {
    final dueDate = DateTime.tryParse(date);
    if (dueDate == null) return date;
    if (overdue) {
      final dateLabel = DateFormat('dd/MM').format(dueDate);
      return time.isEmpty
          ? 'Quá hạn · $dateLabel'
          : 'Quá hạn · $time $dateLabel';
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dueDate.year, dueDate.month, dueDate.day);
    final relative = day == today
        ? 'Hôm nay'
        : day == today.add(const Duration(days: 1))
        ? 'Ngày mai'
        : DateFormat('dd/MM').format(day);
    return time.isEmpty ? relative : '$relative · $time';
  }
}

class _TaskEditorResult {
  const _TaskEditorResult({
    required this.groupId,
    required this.title,
    required this.details,
    required this.dueDate,
    required this.dueTime,
    required this.linkedAccount,
    required this.syncGoogle,
  });

  final String groupId;
  final String title;
  final String details;
  final String dueDate;
  final String dueTime;
  final String linkedAccount;
  final bool syncGoogle;
}

class _TaskEditorSheet extends StatefulWidget {
  const _TaskEditorSheet({
    required this.groups,
    required this.initialGroupId,
    required this.syncGoogleDefault,
    this.initialTask,
  });

  final List<Map<String, dynamic>> groups;
  final String initialGroupId;
  final bool syncGoogleDefault;
  final Map<String, dynamic>? initialTask;

  @override
  State<_TaskEditorSheet> createState() => _TaskEditorSheetState();
}

class _TaskEditorSheetState extends State<_TaskEditorSheet> {
  late final TextEditingController _titleController;
  late final TextEditingController _detailsController;
  late final TextEditingController _accountController;
  late String _groupId;
  late bool _syncGoogle;
  String _dueDate = '';
  String _dueTime = '';

  @override
  void initState() {
    super.initState();
    final task = widget.initialTask;
    _titleController = TextEditingController(
      text: task?['tieu_de'] as String? ?? '',
    );
    _detailsController = TextEditingController(
      text: task?['noi_dung'] as String? ?? '',
    );
    _accountController = TextEditingController(
      text: task?['ma_tb_lien_ket'] as String? ?? '',
    );
    _groupId = task?['nhom_id'] as String? ?? widget.initialGroupId;
    _dueDate = task?['ngay_hen'] as String? ?? '';
    _dueTime = task?['gio_hen'] as String? ?? '';
    _syncGoogle = task == null
        ? widget.syncGoogleDefault
        : (task['sync_google'] as num?)?.toInt() == 1;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _detailsController.dispose();
    _accountController.dispose();
    super.dispose();
  }

  void _applyQuickTime(DateTime day, String time) {
    setState(() {
      _dueDate = DateFormat('yyyy-MM-dd').format(day);
      _dueTime = time;
    });
  }

  Future<void> _chooseDateTime() async {
    final initialDate = DateTime.tryParse(_dueDate) ?? DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2040),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: _dueTime.isEmpty
          ? TimeOfDay.now()
          : TimeOfDay(
              hour: int.parse(_dueTime.split(':')[0]),
              minute: int.parse(_dueTime.split(':')[1]),
            ),
    );
    if (time == null) return;
    _applyQuickTime(
      date,
      '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}',
    );
  }

  void _save() {
    if (_titleController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập tiêu đề công việc.')),
      );
      return;
    }
    Navigator.pop(
      context,
      _TaskEditorResult(
        groupId: _groupId,
        title: _titleController.text.trim(),
        details: _detailsController.text.trim(),
        dueDate: _dueDate,
        dueTime: _dueTime,
        linkedAccount: _accountController.text.trim(),
        syncGoogle: _syncGoogle,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final today = DateTime.now();
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, 12, 18, 18 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFCBD5E1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                widget.initialTask == null
                    ? 'Thêm việc cần nhớ'
                    : 'Sửa công việc',
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _titleController,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Tiêu đề việc *',
                  hintText: 'Ví dụ: Gọi khách hẹn gia hạn',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _detailsController,
                textCapitalization: TextCapitalization.sentences,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Chi tiết ghi chú',
                  hintText: 'Địa chỉ, số điện thoại, nội dung cần nhớ...',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Thời gian nhắc',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 2,
                children: [
                  _quickTimeChip(
                    'Chiều nay · 14:00',
                    () => _applyQuickTime(today, '14:00'),
                  ),
                  _quickTimeChip(
                    'Tối nay · 19:00',
                    () => _applyQuickTime(today, '19:00'),
                  ),
                  _quickTimeChip(
                    'Sáng mai · 08:00',
                    () => _applyQuickTime(
                      today.add(const Duration(days: 1)),
                      '08:00',
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.calendar_month, size: 16),
                    label: const Text('Chọn lịch'),
                    onPressed: _chooseDateTime,
                  ),
                ],
              ),
              if (_dueDate.isNotEmpty)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Đã chọn: $_dueDate${_dueTime.isEmpty ? '' : ' · $_dueTime'}',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() {
                        _dueDate = '';
                        _dueTime = '';
                      }),
                      child: const Text('Bỏ lịch'),
                    ),
                  ],
                ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _groupId,
                decoration: const InputDecoration(
                  labelText: 'Nhóm công việc',
                  border: OutlineInputBorder(),
                ),
                items: widget.groups
                    .map(
                      (group) => DropdownMenuItem(
                        value: group['id'] as String,
                        child: Text(group['ten_nhom'] as String),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null) setState(() => _groupId = value);
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Đẩy sang Google Tasks',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                ),
                subtitle: Text(
                  widget.syncGoogleDefault
                      ? 'Tài khoản đã liên kết Google Tasks'
                      : 'Cần cấp quyền khi bấm Đồng bộ Google Tasks',
                  style: const TextStyle(fontSize: 11),
                ),
                value: _syncGoogle,
                onChanged: (value) => setState(() => _syncGoogle = value),
                activeTrackColor: AppColors.primary,
              ),
              TextField(
                controller: _accountController,
                decoration: const InputDecoration(
                  labelText: 'Mã thuê bao liên kết (tùy chọn)',
                  prefixIcon: Icon(Icons.person_outline),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _save,
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('Lưu công việc'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickTimeChip(String label, VoidCallback onPressed) {
    return ActionChip(
      label: Text(label, style: const TextStyle(fontSize: 11)),
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
    );
  }
}
