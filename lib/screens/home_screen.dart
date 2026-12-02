import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/db_helper.dart';
import '../services/auth_license_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/customer_sort.dart';
import '../services/excel_parser.dart';
import '../services/google_account_service.dart';
import '../services/payment_reminder_message.dart';
import '../services/search_normalizer.dart';
import '../theme/app_theme.dart';
import '../widgets/app_motion.dart';
import '../widgets/customer_card.dart';
import 'task_notes_screen.dart';
import 'quick_assign_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _NoteEditResult {
  const _NoteEditResult({
    required this.method,
    required this.note,
    required this.clearCoordinates,
  });

  final String method;
  final String note;
  final bool clearCoordinates;
}

class _NoteMethodDialog extends StatefulWidget {
  const _NoteMethodDialog({
    required this.customerName,
    required this.initialMethod,
    required this.initialNote,
    required this.hasCoordinates,
  });

  final String customerName;
  final String initialMethod;
  final String initialNote;
  final bool hasCoordinates;

  @override
  State<_NoteMethodDialog> createState() => _NoteMethodDialogState();
}

class _NoteMethodDialogState extends State<_NoteMethodDialog> {
  late final TextEditingController _noteController;
  late String _selectedMethod;
  bool _clearCoordinates = false;

  @override
  void initState() {
    super.initState();
    _noteController = TextEditingController(text: widget.initialNote);
    _selectedMethod = widget.initialMethod;
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.customerName,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Hình thức thu cố định (Lưu vào Sổ tay):',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: ['TT', 'CK', 'TTT', 'IN HÓA ĐƠN', 'HD'].map((method) {
              return ChoiceChip(
                label: Text(method),
                selected: _selectedMethod == method,
                onSelected: (selected) =>
                    setState(() => _selectedMethod = selected ? method : ''),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _noteController,
            decoration: const InputDecoration(
              labelText: 'Ghi chú đường đi / Nhắc nhở',
              hintText: 'VD: Gần Thu Phượng, Ghé a râu lấy...',
              border: OutlineInputBorder(),
            ),
            maxLines: 2,
          ),
          if (widget.hasCoordinates)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Xóa tọa độ GPS đã lưu'),
              value: _clearCoordinates,
              onChanged: (value) =>
                  setState(() => _clearCoordinates = value ?? false),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            FocusScope.of(context).unfocus();
            Navigator.of(context).pop();
          },
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: () {
            FocusScope.of(context).unfocus();
            Navigator.of(context).pop(
              _NoteEditResult(
                method: _selectedMethod,
                note: _noteController.text.trim(),
                clearCoordinates: _clearCoordinates,
              ),
            );
          },
          child: const Text('Lưu lại'),
        ),
      ],
    );
  }
}

class _HomeScreenState extends State<HomeScreen> {
  List<Map<String, dynamic>> _allData = [];
  List<Map<String, dynamic>> _filteredData = [];
  List<Map<String, dynamic>> _renewals = [];
  int _soTayCount = 0;
  int _cashTotal = 0;
  int _debtTotal = 0;
  int _writtenOffTotal = 0;
  int _cashCustomerCount = 0;
  int _todayActivityCount = 0;
  bool _hasCloudChanges = false;
  bool _isSyncing = false;
  bool _isTaskNotesSyncing = false;
  bool _isSigningOut = false;
  bool _nearbyMode = false;
  bool _isLocating = false;
  int _selectedTabIndex = 0;
  int _taskNotesPendingCount = 0;
  final _taskNotesKey = GlobalKey<TaskNotesScreenState>();
  Position? _myPos;
  double? _radiusMeters = 500;
  int _statusBeforeNearby = -1;

  String _searchQuery = '';
  final _searchController = TextEditingController();
  final _renewalSearchController = TextEditingController();
  Timer? _searchDebounce;
  String _renewalSearchQuery = '';
  String _renewalFilter = 'all';
  String _selectedArea = 'Tất cả';
  String _selectedMethod =
      'Có đánh dấu HT'; // Mặc định lọc khách có đánh dấu TT/CK/HD...
  int _selectedStatus =
      -1; // -1: Tất cả, 99: Tác động hôm nay, 0: Chưa thu, 1: Đã thu TM, 2: Đã gạch nợ cước, 3: Đã gạch chưa thu, 4: Hẹn lại
  bool _onlyUrgentBlock = false;
  CustomerSortOrder _customerSortOrder = CustomerSortOrder.defaultOrder;

  final currencyFmt = NumberFormat.currency(
    locale: 'vi_VN',
    symbol: 'đ',
    decimalDigits: 0,
  );

  String get _todayStr => DateFormat('yyyy-MM-dd').format(DateTime.now());

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _renewalSearchController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final userId = DbHelper.currentUserId;
    final database = await DbHelper.db;
    final rows = await database.query(
      'khach_hang',
      where: 'user_id = ? AND (con_ton_cuoc = ? OR trang_thai IN (?, ?))',
      whereArgs: [userId, 1, 1, 3],
      orderBy: 'ho_ten ASC',
    );
    final coordinateRows = await database.query(
      'so_tay_khach_hang',
      columns: ['ma_tb', 'latitude', 'longitude'],
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    final coordinatesByAccount = {
      for (final row in coordinateRows) row['ma_tb'].toString(): row,
    };
    final soTayRows = await database.rawQuery(
      'SELECT COUNT(*) as cnt FROM so_tay_khach_hang '
      "WHERE user_id = ? AND (hinh_thuc != '' OR ghi_chu != '')",
      [userId],
    );
    final int stCount = Sqflite.firstIntValue(soTayRows) ?? 0;
    final renewals = await DbHelper.getRenewals();

    final data = rows
        .map((row) {
          final coordinates = coordinatesByAccount[row['ma_tb'].toString()];
          return {
            ...row,
            'latitude': coordinates?['latitude'],
            'longitude': coordinates?['longitude'],
            '_formatted_ton_cuoc': currencyFmt.format(row['ton_cuoc'] ?? 0),
            '_search_index': normalizeSearchText(
              [
                row['ho_ten'],
                row['dia_chi'],
                row['ma_tb'],
                row['sdt'],
                row['ghi_chu'],
              ].map((value) => value?.toString() ?? '').join(' '),
            ),
          };
        })
        .toList(growable: false);
    final hasCloudChanges = await CloudSyncService.instance.hasPendingChanges();
    if (!mounted) return;
    setState(() {
      _allData = data;
      _renewals = renewals;
      _soTayCount = stCount;
      _filteredData = _filterData(data);
      _hasCloudChanges = hasCloudChanges;
      _recalculateStats();
    });
  }

  void _recalculateStats() {
    var cashTotal = 0;
    var debtTotal = 0;
    var writtenOffTotal = 0;
    var cashCustomerCount = 0;
    var todayActivityCount = 0;
    final today = _todayStr;

    for (final customer in _allData) {
      final status = (customer['trang_thai'] as num?)?.toInt() ?? 0;
      final amount = (customer['ton_cuoc'] as num?)?.toInt() ?? 0;
      final updatedDate = (customer['ngay_cap_nhat'] ?? '').toString();
      if (status == 1) {
        cashTotal += amount;
        cashCustomerCount++;
      } else if (status == 2) {
        debtTotal += amount;
      } else if (status == 3) {
        writtenOffTotal += amount;
      }
      if (status != 0 && updatedDate == today) todayActivityCount++;
    }

    _cashTotal = cashTotal;
    _debtTotal = debtTotal;
    _writtenOffTotal = writtenOffTotal;
    _cashCustomerCount = cashCustomerCount;
    _todayActivityCount = todayActivityCount;
  }

  List<Map<String, dynamic>> _filterData(Iterable<Map<String, dynamic>> data) {
    final q = normalizeSearchText(_searchQuery);
    final today = _todayStr;

    final filtered = data.where((item) {
      if (_nearbyMode) {
        final latitude = item['latitude'];
        final longitude = item['longitude'];
        if (item['trang_thai'] != 0 ||
            _myPos == null ||
            latitude is! num ||
            longitude is! num) {
          return false;
        }
        final distance = Geolocator.distanceBetween(
          _myPos!.latitude,
          _myPos!.longitude,
          latitude.toDouble(),
          longitude.toDouble(),
        );
        if (_radiusMeters != null && distance > _radiusMeters!) return false;
        item['_distanceMeters'] = distance;
      }

      // Nếu chọn tab "Tác động hôm nay" (status == 99)
      if (_nearbyMode) {
        if (item['trang_thai'] != 0) return false;
      } else if (_selectedStatus == 99) {
        final String ngay = (item['ngay_cap_nhat'] ?? '').toString();
        final int st = (item['trang_thai'] as int?) ?? 0;
        if (ngay != today || st == 0) return false;
      } else if (_selectedStatus != -1) {
        if (item['trang_thai'] != _selectedStatus) return false;
      }

      if (!_nearbyMode &&
          _selectedArea != 'Tất cả' &&
          item['khu_vuc'] != _selectedArea) {
        return false;
      }

      if (!_nearbyMode && _selectedMethod != 'Tất cả') {
        String ht = (item['hinh_thuc'] ?? '').toString().toUpperCase().trim();
        String gc = (item['ghi_chu'] ?? '').toString().trim();
        if (_selectedMethod == 'Có đánh dấu HT') {
          if (ht.isEmpty && gc.isEmpty) return false;
        } else if (_selectedMethod == 'Trống') {
          if (ht.isNotEmpty) return false;
        } else if (ht != _selectedMethod) {
          return false;
        }
      }

      if (!_nearbyMode && _onlyUrgentBlock) {
        String chan = (item['du_kien_chan'] ?? '').toString();
        if (chan.isEmpty) return false;
      }

      if (q.isNotEmpty) {
        final searchIndex = (item['_search_index'] ?? '').toString();
        if (!searchIndex.contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();
    if (_nearbyMode) {
      filtered.sort(
        (a, b) => (a['_distanceMeters'] as double).compareTo(
          b['_distanceMeters'] as double,
        ),
      );
      return filtered;
    }
    return sortCustomers(filtered, _customerSortOrder);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _signOut() async {
    if (_isSigningOut) return;
    final shouldSignOut = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Đăng xuất?'),
        content: const Text('Bạn có chắc muốn đăng xuất khỏi tài khoản này?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Ở lại'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Đăng xuất'),
          ),
        ],
      ),
    );
    if (shouldSignOut != true || !mounted) return;

    setState(() => _isSigningOut = true);
    try {
      await GoogleAccountService.instance.signOut();
      await FirebaseAuth.instance.signOut();
      DbHelper.clearCurrentUserId();
    } on FirebaseAuthException catch (error) {
      _showMessage('Không thể đăng xuất: ${error.message ?? error.code}');
    } on Exception catch (error) {
      _showMessage('Không thể đăng xuất: $error');
    } finally {
      if (mounted) setState(() => _isSigningOut = false);
    }
  }

  Future<void> _openQuickAssign() async {
    final completed = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const QuickAssignScreen()));
    if (completed == true && mounted) await _loadData();
  }

  void _openLinkedCustomer(String account) {
    setState(() {
      _selectedTabIndex = 0;
      _selectedStatus = -1;
      _selectedArea = 'Tất cả';
      _selectedMethod = 'Tất cả';
      _searchQuery = account;
      _searchController.text = account;
      _filteredData = _filterData(_allData);
    });
  }

  Widget _buildTaskNotesTab() => TaskNotesScreen(
    key: _taskNotesKey,
    onOpenCustomer: _openLinkedCustomer,
    onPendingCountChanged: (count) {
      if (mounted && count != _taskNotesPendingCount) {
        setState(() => _taskNotesPendingCount = count);
      }
    },
    onSyncStateChanged: (syncing) {
      if (mounted && syncing != _isTaskNotesSyncing) {
        setState(() => _isTaskNotesSyncing = syncing);
      }
    },
  );

  Future<void> _showRenewalEditor({
    Map<String, dynamic>? renewal,
    DateTime? renewalDate,
  }) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _RenewalEditorSheet(
        initialRenewal: renewal,
        initialDate: renewalDate,
        onSave: (values) => DbHelper.saveRenewal(
          id: values['id'] as String?,
          account: values['ma_tb'] as String,
          name: values['ho_ten'] as String,
          phone: values['sdt'] as String,
          address: values['dia_chi'] as String,
          note: values['ghi_chu'] as String,
          renewalDate: values['ngay_gia_han'] as DateTime,
          months: values['so_thang'] as int,
        ),
      ),
    );
    if (saved == true && mounted) {
      await _loadData();
      _showMessage('Đã lưu thông tin gia hạn.');
    }
  }

  Future<void> _continueRenewal(Map<String, dynamic> renewal) async {
    final today = DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    final expiry = DateTime.parse(renewal['ngay_het_han'] as String);
    final nextStart = expiry.isAfter(todayOnly) ? expiry : todayOnly;
    await _showRenewalEditor(renewal: renewal, renewalDate: nextStart);
  }

  Future<void> _confirmDeleteRenewal(Map<String, dynamic> renewal) async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa khách gia hạn?'),
        content: Text(
          'Xóa thông tin gia hạn của ${renewal['ho_ten']} '
          '(${renewal['ma_tb']}) khỏi danh sách?',
        ),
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
    if (shouldDelete != true || !mounted) return;
    try {
      await DbHelper.deleteRenewal(renewal['id'] as String);
      await _loadData();
      _showMessage('Đã xóa khách khỏi danh sách gia hạn.');
    } on Exception catch (error) {
      _showMessage('Không thể xóa khách gia hạn: $error');
    }
  }

  Future<void> _showRenewalPhoneActions(Map<String, dynamic> renewal) async {
    final phone = (renewal['sdt'] ?? '').toString().trim();
    if (phone.isEmpty) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Sao chép số điện thoại'),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
            ListTile(
              leading: const Icon(Icons.call_rounded),
              title: const Text('Gọi điện'),
              onTap: () => Navigator.pop(context, 'call'),
            ),
            ListTile(
              leading: const Icon(Icons.sms_outlined),
              title: const Text('Nhắn tin gia hạn'),
              onTap: () => Navigator.pop(context, 'sms'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'copy') {
      await _copyText('SĐT', phone);
    } else if (action == 'call') {
      await _launchContactUri(Uri(scheme: 'tel', path: phone), 'gọi điện');
    } else if (action == 'sms') {
      final name = (renewal['ho_ten'] ?? '').toString().trim();
      final expiry = DateFormat(
        'dd/MM/yyyy',
      ).format(DateTime.parse(renewal['ngay_het_han'] as String));
      final message =
          'Xin chào $name, dịch vụ của quý khách dự kiến hết hạn ngày '
          '$expiry. Vui lòng liên hệ để được hỗ trợ gia hạn.';
      await _launchContactUri(
        Uri(scheme: 'sms', path: phone, queryParameters: {'body': message}),
        'nhắn tin',
      );
    }
  }

  Future<void> _showRenewalDialog() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _showMessage('Vui lòng đăng nhập lại trước khi gia hạn.');
      return;
    }

    final paymentReference = AuthLicenseService.renewalPaymentReference(
      user.uid,
      email: user.email,
    );
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Gia hạn bản quyền'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '${AuthLicenseService.renewalAmountVnd} đ / '
                '${AuthLicenseService.renewalDurationDays} ngày',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Image.network(
                AuthLicenseService.vietQrPaymentUri(
                  user.uid,
                  email: user.email,
                ).toString(),
                height: 240,
                width: 240,
                webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
                errorBuilder: (context, error, stackTrace) => const SizedBox(
                  height: 120,
                  child: Center(child: Text('Không tải được mã VietQR.')),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '${AuthLicenseService.renewalBankName}\n'
                'Số tài khoản: ${AuthLicenseService.renewalAccountNumber}\n'
                'Chủ tài khoản: ${AuthLicenseService.renewalAccountName}',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              SelectableText(
                'Nội dung chuyển khoản: $paymentReference',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const Text(
                'Chức năng gửi biên lai trong ứng dụng đang tạm hoãn. '
                'Sau khi chuyển khoản, vui lòng liên hệ quản trị viên để '
                'xác nhận thanh toán.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  Future<bool> _ensureLocationPermission() async {
    try {
      if (!Platform.isAndroid && !Platform.isIOS) {
        _showMessage('Định vị chỉ hỗ trợ trên Android và iPhone.');
        return false;
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showMessage('Hãy bật dịch vụ định vị trên điện thoại.');
        return false;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _showMessage(
          permission == LocationPermission.deniedForever
              ? 'Quyền vị trí bị từ chối vĩnh viễn. Hãy bật quyền trong Cài đặt.'
              : 'Ứng dụng cần quyền vị trí để định vị.',
        );
        return false;
      }
      return true;
    } on Exception catch (error) {
      _showMessage('Không thể kiểm tra quyền định vị: $error');
      return false;
    }
  }

  Future<Position?> _getCurrentPosition() async {
    try {
      if (!await _ensureLocationPermission()) return null;
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
    } on Exception catch (error) {
      _showMessage('Không lấy được vị trí GPS: $error');
      return null;
    }
  }

  Future<void> _saveCustomerLocation(Map<String, dynamic> item) async {
    final position = await _getCurrentPosition();
    if (position == null || !mounted) return;

    final database = await DbHelper.db;
    final updatedAt = DateTime.now().toIso8601String();
    await database.insert('so_tay_khach_hang', {
      'user_id': DbHelper.currentUserId,
      'ma_tb': item['ma_tb'],
      'ho_ten': item['ho_ten'] ?? '',
      'dia_chi': item['dia_chi'] ?? '',
      'sdt': item['sdt'] ?? '',
      'dich_vu': item['dich_vu'] ?? '',
      'to_thu_goc': item['to_thu_goc'] ?? '',
      'khu_vuc': item['khu_vuc'] ?? '',
      'hinh_thuc': item['hinh_thuc'] ?? '',
      'ghi_chu': item['ghi_chu'] ?? '',
      'latitude': position.latitude,
      'longitude': position.longitude,
      'co_thay_doi': 1,
      'updated_at': updatedAt,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (!mounted) return;
    _updateCustomerInMemory(item['ma_tb'].toString(), {
      'latitude': position.latitude,
      'longitude': position.longitude,
    });
    setState(() => _hasCloudChanges = true);
    _showMessage('Đã lưu vị trí GPS cho thuê bao ${item['ma_tb']}.');
  }

  Future<void> _toggleNearbyMode() async {
    if (_nearbyMode) {
      setState(() {
        _nearbyMode = false;
        _myPos = null;
        _selectedStatus = _statusBeforeNearby;
        _filteredData = _filterData(_allData);
      });
      return;
    }
    if (_isLocating) return;
    setState(() => _isLocating = true);
    if (!await _ensureLocationPermission()) {
      if (mounted) setState(() => _isLocating = false);
      return;
    }
    Position? recentPosition;
    try {
      recentPosition = await Geolocator.getLastKnownPosition();
    } on Exception catch (error) {
      _showMessage('Không đọc được vị trí gần nhất: $error');
    }
    if (!mounted) return;
    if (recentPosition != null) {
      _enableNearbyMode(recentPosition);
      unawaited(_refreshNearbyPosition());
      return;
    }
    final position = await _getCurrentPosition();
    if (!mounted) return;
    if (position != null) {
      _enableNearbyMode(position);
    } else {
      setState(() => _isLocating = false);
    }
  }

  void _enableNearbyMode(Position position) {
    setState(() {
      _statusBeforeNearby = _selectedStatus;
      _selectedStatus = 0;
      _nearbyMode = true;
      _myPos = position;
      _isLocating = false;
      _filteredData = _filterData(_allData);
    });
  }

  Future<void> _refreshNearbyPosition() async {
    final position = await _getCurrentPosition();
    if (!mounted) return;
    setState(() {
      _isLocating = false;
      if (position != null && _nearbyMode) {
        _myPos = position;
        _filteredData = _filterData(_allData);
      }
    });
  }

  String _formatDistance(double distanceMeters) {
    if (distanceMeters >= 1000) {
      return 'Cách ${(distanceMeters / 1000).toStringAsFixed(1)} km';
    }
    return 'Cách ${distanceMeters.round()} m';
  }

  void _applyFilters([VoidCallback? update]) {
    setState(() {
      update?.call();
      _filteredData = _filterData(_allData);
    });
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      _applyFilters(() => _searchQuery = value);
    });
  }

  void _updateCustomerInMemory(
    String account,
    Map<String, Object?> changes, {
    bool removeIfNoLongerActive = false,
  }) {
    setState(() {
      Map<String, dynamic>? customer;
      for (final row in _allData) {
        if (row['ma_tb'].toString() == account) {
          customer = row;
          break;
        }
      }
      if (customer != null) {
        customer.addAll(changes);
        customer['_search_index'] = normalizeSearchText(
          [
            customer['ho_ten'],
            customer['dia_chi'],
            customer['ma_tb'],
            customer['sdt'],
            customer['ghi_chu'],
          ].map((value) => value?.toString() ?? '').join(' '),
        );
      }

      if (removeIfNoLongerActive) {
        _allData.removeWhere((row) {
          if (row['ma_tb'].toString() != account) return false;
          final status = (row['trang_thai'] as num?)?.toInt() ?? 0;
          final isOutstanding = (row['con_ton_cuoc'] as num?)?.toInt() == 1;
          return !isOutstanding && status != 1 && status != 3;
        });
      }
      _recalculateStats();
      _filteredData = _filterData(_allData);
    });
  }

  Future<void> _updateStatus(String maTb, int newStatus) async {
    Map<String, dynamic>? previousCustomer;
    for (final customer in _allData) {
      if (customer['ma_tb'].toString() == maTb) {
        previousCustomer = customer;
        break;
      }
    }
    final previousValues = <String, Object?>{
      'trang_thai': previousCustomer?['trang_thai'] ?? 0,
      'ngay_cap_nhat': previousCustomer?['ngay_cap_nhat'] ?? '',
      'gio_cap_nhat': previousCustomer?['gio_cap_nhat'] ?? '',
      'co_thay_doi': previousCustomer?['co_thay_doi'] ?? 0,
      'updated_at': previousCustomer?['updated_at'],
    };

    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final timeStr = DateFormat('HH:mm').format(now);
    final changes = <String, Object?>{
      'trang_thai': newStatus,
      'ngay_cap_nhat': newStatus == 0 ? '' : today,
      'gio_cap_nhat': newStatus == 0 ? '' : timeStr,
      'co_thay_doi': 1,
      'updated_at': now.toIso8601String(),
    };

    _updateCustomerInMemory(maTb, changes);

    try {
      final database = await DbHelper.db;
      final updatedRows = await database.transaction((transaction) async {
        final updated = await transaction.update(
          'khach_hang',
          changes,
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: [DbHelper.currentUserId, maTb],
        );
        return updated;
      });
      if (!mounted) return;
      if (updatedRows == 0) {
        _updateCustomerInMemory(maTb, previousValues);
        _showMessage('Không tìm thấy thuê bao $maTb để cập nhật.');
        return;
      }

      _updateCustomerInMemory(maTb, const {}, removeIfNoLongerActive: true);
      setState(() => _hasCloudChanges = true);
      _showMessage('Đã cập nhật trạng thái thu.');
    } on Exception catch (error) {
      if (!mounted) return;
      _updateCustomerInMemory(maTb, previousValues);
      _showMessage('Không thể cập nhật trạng thái thu: $error');
    }
  }

  Future<void> _showPhoneActions(Map<String, dynamic> customer) async {
    final phone = (customer['sdt'] ?? '').toString().trim();
    if (phone.isEmpty) return;
    final name = (customer['ho_ten'] ?? '').toString().trim();
    final amount = currencyFmt.format(customer['ton_cuoc'] ?? 0);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('Sao chép số điện thoại'),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
            ListTile(
              leading: const Icon(Icons.call),
              title: const Text('Gọi điện'),
              onTap: () => Navigator.pop(context, 'call'),
            ),
            ListTile(
              leading: const Icon(Icons.sms_outlined),
              title: const Text('Nhắn tin mẫu nhắc cước'),
              onTap: () => Navigator.pop(context, 'sms'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'copy') {
      await _copyText('SĐT', phone);
    } else if (action == 'call') {
      await _launchContactUri(Uri(scheme: 'tel', path: phone), 'gọi điện');
    } else if (action == 'sms') {
      final message = buildPaymentReminderMessage(
        account: (customer['ma_tb'] ?? '').toString(),
        customerName: name,
        address: (customer['dia_chi'] ?? '').toString(),
        service: (customer['dich_vu'] ?? '').toString(),
        amount: amount,
        scheduledBlockDate: (customer['du_kien_chan'] ?? '').toString(),
      );
      await _launchContactUri(
        Uri(scheme: 'sms', path: phone, queryParameters: {'body': message}),
        'nhắn tin',
      );
    }
  }

  Future<void> _launchContactUri(Uri uri, String action) async {
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        _showMessage('Không thể mở ứng dụng để $action.');
      }
    } on Exception catch (error) {
      _showMessage('Không thể $action: $error');
    }
  }

  Future<void> _openCustomerMaps(Map<String, dynamic> customer) async {
    final latitude = customer['latitude'];
    final longitude = customer['longitude'];
    if (latitude is! num || longitude is! num) return;
    final uri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': '${latitude.toDouble()},${longitude.toDouble()}',
    });
    await _launchContactUri(uri, 'mở Google Maps');
  }

  Future<void> _showCloudSyncDialog() async {
    if (_isSyncing) return;
    late final MergePreview preview;
    try {
      preview = await CloudSyncService.instance.previewSync();
    } on Exception catch (error) {
      _showMessage('Không thể kiểm tra dữ liệu đồng bộ Google Drive: $error');
      return;
    }
    if (!mounted) return;

    final request = await showDialog<_CloudSyncChoice>(
      context: context,
      builder: (context) => _CloudSyncDialog(preview: preview),
    );
    if (request == null || request == _CloudSyncChoice.cancel || !mounted) {
      return;
    }

    final selectedSnapshot = switch (request) {
      _CloudSyncChoice.merge => preview.mergedData,
      _CloudSyncChoice.useDeviceCycle => preview.localSnapshot!,
      _CloudSyncChoice.useDriveCycle => preview.cloudSnapshot!,
      _CloudSyncChoice.cancel => preview.mergedData,
    };
    if (preview.hasBillingCycleMismatch && request != _CloudSyncChoice.merge) {
      selectedSnapshot['gia_han'] = preview.mergedData['gia_han'];
    }

    setState(() => _isSyncing = true);
    try {
      await CloudSyncService.instance.commitSync(
        selectedSnapshot,
        allowBillingCycleReplacement: preview.hasBillingCycleMismatch,
      );
      await _loadData();
      if (mounted) setState(() => _hasCloudChanges = false);
      _showMessage('Đã đồng bộ máy và Google Drive theo dữ liệu đã đối chiếu.');
    } on Exception catch (error) {
      _showMessage('Đồng bộ thất bại: $error');
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  Future<void> _copyText(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã sao chép $label: $value'),
        duration: const Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _editNoteAndMethod(Map<String, dynamic> item) async {
    final result = await showDialog<_NoteEditResult>(
      context: context,
      builder: (_) => _NoteMethodDialog(
        customerName: (item['ho_ten'] ?? item['ma_tb']).toString(),
        initialMethod: (item['hinh_thuc'] ?? '').toString(),
        initialNote: (item['ghi_chu'] ?? '').toString(),
        hasCoordinates: item['latitude'] != null && item['longitude'] != null,
      ),
    );
    if (result == null || !mounted) return;

    final database = await DbHelper.db;
    final String maTb = item['ma_tb'].toString();
    final updatedAt = DateTime.now().toIso8601String();

    // Cập nhật đồng thời vào bảng hiện tại và Sổ tay vĩnh viễn
    await database.transaction((transaction) async {
      await transaction.update(
        'khach_hang',
        {'hinh_thuc': result.method, 'ghi_chu': result.note, 'co_thay_doi': 1},
        where: 'user_id = ? AND ma_tb = ?',
        whereArgs: [DbHelper.currentUserId, maTb],
      );
      await transaction.insert('so_tay_khach_hang', {
        'user_id': DbHelper.currentUserId,
        'ma_tb': maTb,
        'ho_ten': item['ho_ten'] ?? '',
        'dia_chi': item['dia_chi'] ?? '',
        'sdt': item['sdt'] ?? '',
        'dich_vu': item['dich_vu'] ?? '',
        'to_thu_goc': item['to_thu_goc'] ?? '',
        'khu_vuc': item['khu_vuc'] ?? '',
        'hinh_thuc': result.method,
        'ghi_chu': result.note,
        'latitude': result.clearCoordinates ? null : item['latitude'],
        'longitude': result.clearCoordinates ? null : item['longitude'],
        'co_thay_doi': 1,
        'updated_at': updatedAt,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    _updateCustomerInMemory(maTb, {
      'hinh_thuc': result.method,
      'ghi_chu': result.note,
      'latitude': result.clearCoordinates ? null : item['latitude'],
      'longitude': result.clearCoordinates ? null : item['longitude'],
    });
    setState(() => _hasCloudChanges = true);
  }

  Future<void> _showMissingFrequentCustomers(
    List<Map<String, dynamic>> customers,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Khách quen vắng mặt'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Có ${customers.length} khách quen thu trực tiếp tháng trước '
                'nhưng không có trong file Đầu kỳ tháng này:',
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 280,
                child: ListView.builder(
                  itemCount: customers.length,
                  itemBuilder: (context, index) {
                    final customer = customers[index];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        (customer['ho_ten'] ?? 'Chưa có tên').toString(),
                      ),
                      subtitle: Text(
                        '${customer['ma_tb']} • ${customer['hinh_thuc']}',
                      ),
                    );
                  },
                ),
              ),
              const Text('Danh sách này chỉ để kiểm tra, không tự xóa khách.'),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Đã kiểm tra'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAndImportFile() async {
    final mode = await showDialog<ImportFileMode>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Chọn chế độ nạp file (.xlsx / .csv)',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Sổ tay đang nhớ: $_soTayCount thuê bao có Hình thức / Ghi chú.',
              style: TextStyle(
                fontSize: 13,
                color: Colors.teal.shade800,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              '• Đầu kỳ: cập nhật danh sách và số liệu kỳ cước.\n'
              '• Tồn cước: cập nhật danh sách còn nợ và ẩn mã đã vắng khỏi file.\n'
              '• Chỉ học Sổ tay: chỉ lưu thông tin/hình thức/ghi chú, không sửa kỳ cước.',
              style: TextStyle(fontSize: 13.5),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () =>
                    Navigator.pop(ctx, ImportFileMode.beginningBalance),
                child: const Text('Nạp Đầu kỳ'),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.pop(ctx, ImportFileMode.arrears),
                child: const Text('Nạp Tồn cước ngày'),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () =>
                    Navigator.pop(ctx, ImportFileMode.notebookOnly),
                child: const Text('Chỉ học Sổ tay'),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Hủy'),
          ),
        ],
      ),
    );

    if (mode == null) return;

    final selectedFile = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (selectedFile == null || !mounted) return;

    late final List<ParsedWorkbookSheet> workbook;
    try {
      workbook = await _withImportProgress(
        'Đang đọc file...',
        () async => ExcelParser.parseWorkbook(
          selectedFile.name,
          await selectedFile.readAsBytes(),
        ),
      );
    } on Exception catch (error) {
      _showMessage('Không thể đọc file: $error');
      return;
    }

    final sheets = workbook.map((sheet) => sheet.rows).toList();
    final validIndexes = DbHelper.findImportableSheetIndexes(sheets);
    if (validIndexes.isEmpty) {
      _showMessage(
        'Không tìm thấy sheet có dòng tiêu đề "Số thuê bao" hoặc "Mã account".',
      );
      return;
    }
    final selectedIndexes = validIndexes.length == 1
        ? validIndexes
        : await _chooseImportSheets(validIndexes, workbook);
    if (selectedIndexes == null || selectedIndexes.isEmpty || !mounted) return;
    final selectedSheets = [for (final index in selectedIndexes) sheets[index]];
    final isTonCuoc = mode == ImportFileMode.arrears;
    final notebookOnly = mode == ImportFileMode.notebookOnly;

    late final ImportPreview preview;
    try {
      preview = await DbHelper.previewImportRowsList(
        selectedSheets,
        isTonCuocFile: isTonCuoc,
        notebookOnly: notebookOnly,
      );
    } on Exception catch (error) {
      _showMessage('Không thể xem trước dữ liệu: $error');
      return;
    }
    if (!mounted) return;
    if (preview.totalAccounts == 0) {
      _showMessage('Sheet đã chọn không có mã thuê bao để nạp.');
      return;
    }
    final confirmation = await _confirmImport(preview, mode);
    if (confirmation == null || !mounted) return;

    late final ImportResult importResult;
    String? monthlyBackupError;
    try {
      importResult = await _withImportProgress('Đang lưu dữ liệu...', () async {
        if (mode == ImportFileMode.beginningBalance &&
            await DbHelper.hasLocalCustomerData()) {
          try {
            final beforeImport = await CloudSyncService.instance.previewSync();
            if (beforeImport.hasBillingCycleMismatch) {
              throw Exception(
                'Kỳ cước trên máy và Google Drive khác nhau. Hãy mở Đồng bộ '
                'để chọn bộ dữ liệu cần thay thế trước khi nạp đầu kỳ.',
              );
            }
            await CloudSyncService.instance.commitSync(
              beforeImport.mergedData,
              createMonthlySnapshot: true,
            );
          } on Exception catch (error) {
            monthlyBackupError = error.toString();
          }
        }
        final result = await DbHelper.importRowsList(
          selectedSheets,
          isTonCuocFile: isTonCuoc,
          notebookOnly: notebookOnly,
          updateCurrentForAllSheets: true,
          amountsInThousands: confirmation.amountsInThousands,
        );
        await _loadData();
        return result;
      });
    } on Exception catch (error) {
      _showMessage('Không thể nạp file: $error');
      return;
    }
    if (!mounted) return;

    final importSummary = switch (mode) {
      ImportFileMode.arrears =>
        'Đã nạp Tồn cước (${importResult.processedCount} thuê bao còn tồn).',
      ImportFileMode.notebookOnly =>
        'Đã học Sổ tay (${importResult.processedCount} thuê bao); kỳ cước không thay đổi.',
      ImportFileMode.beginningBalance =>
        'Đã nạp Đầu kỳ (${importResult.processedCount} thuê bao).',
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          monthlyBackupError == null
              ? importSummary
              : '$importSummary\nKhông tạo được bản chốt tháng trên Google Drive: '
                    '$monthlyBackupError',
        ),
      ),
    );
    if (mode == ImportFileMode.beginningBalance) {
      await _showCloudSyncDialog();
    }
    if (importResult.missingFrequentCustomers.isNotEmpty && mounted) {
      await _showMissingFrequentCustomers(
        importResult.missingFrequentCustomers,
      );
    }
  }

  Future<T> _withImportProgress<T>(
    String message,
    Future<T> Function() task,
  ) async {
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          content: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 20),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    );
    try {
      return await task();
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  Future<List<int>?> _chooseImportSheets(
    List<int> validIndexes,
    List<ParsedWorkbookSheet> workbook,
  ) {
    return showDialog<List<int>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Chọn sheet cần nạp'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final index in validIndexes)
                ListTile(
                  title: Text(workbook[index].name),
                  onTap: () => Navigator.pop(context, [index]),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, validIndexes),
            child: const Text('Gộp tất cả sheet'),
          ),
        ],
      ),
    );
  }

  Future<_ImportConfirmation?> _confirmImport(
    ImportPreview preview,
    ImportFileMode mode,
  ) {
    return showDialog<_ImportConfirmation>(
      context: context,
      builder: (context) {
        var amountsInThousands = false;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Xem trước dữ liệu nạp'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Tổng mã đọc được: ${preview.totalAccounts}'),
                  Text('Số mã mới: ${preview.newAccounts}'),
                  Text(
                    'Số mã sẽ bị ẩn (hết tồn): '
                    '${mode == ImportFileMode.arrears ? preview.hiddenAccounts : 0}',
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: amountsInThousands,
                    onChanged: (value) => setDialogState(
                      () => amountsInThousands = value ?? false,
                    ),
                    title: const Text(
                      'File tính theo đơn vị nghìn đồng (x1.000)',
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (mode == ImportFileMode.notebookOnly)
                    const Text(
                      'Chế độ này chỉ ghi Sổ tay; bảng kỳ cước không bị thay đổi.',
                    ),
                  if (mode == ImportFileMode.arrears)
                    const Text(
                      'Mã vắng khỏi file sẽ được ẩn khỏi danh sách tồn, trừ '
                      'trạng thái đã thu hoặc gạch chưa thu.',
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(
                  context,
                  _ImportConfirmation(amountsInThousands: amountsInThousands),
                ),
                child: const Text('Xác nhận nạp'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _exportNotebookBackup() async {
    try {
      final snapshot = await DbHelper.readLocalSnapshot();
      final customers = snapshot['so_tay'] as List<Map<String, dynamic>>;
      final backup = DbHelper.encodeNotebookBackup(
        customers,
        kyCuoc: snapshot['ky_cuoc'] as List<Map<String, dynamic>>,
        giaHan: snapshot['gia_han'] as List<Map<String, dynamic>>,
        nhomGhiChu: snapshot['nhom_ghi_chu'] as List<Map<String, dynamic>>,
        ghiChu: snapshot['ghi_chu'] as List<Map<String, dynamic>>,
        pretty: true,
        ownerUid: snapshot['owner_uid'] as String?,
        billingCycle: snapshot['billing_cycle'] as String?,
      );
      final fileName =
          'So_Tay_Khach_Hang_${DateTime.now().microsecondsSinceEpoch}.json';
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              Uint8List.fromList(utf8.encode(backup)),
              mimeType: 'application/json',
            ),
          ],
          fileNameOverrides: [fileName],
          text: 'Bản sao lưu dữ liệu và trạng thái thu',
        ),
      );
      _showMessage('Đã tạo bản sao lưu gồm ${customers.length} khách hàng.');
    } on Exception catch (error) {
      _showMessage('Không thể sao lưu Sổ tay: $error');
    }
  }

  Future<void> _restoreNotebookBackup() async {
    final source = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Khôi phục bản sao lưu'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
        ],
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              title: const Text('Chọn bản lưu trên Google Drive'),
              onTap: () => Navigator.pop(context, 'cloud'),
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('Bản dự phòng cục bộ gần nhất'),
              onTap: () => Navigator.pop(context, 'local'),
            ),
            ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: const Text('Khôi phục từ file JSON'),
              onTap: () => Navigator.pop(context, 'file'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || source == null) return;
    if (source == 'cloud') {
      await _restoreCloudBackup();
      return;
    }
    if (source == 'local') {
      await _restoreLocalSafetyBackup();
      return;
    }

    try {
      final selectedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (selectedFile == null) return;

      final customers = DbHelper.parseNotebookBackup(
        utf8.decode(await selectedFile.readAsBytes()),
      );
      if (!mounted) return;
      final soTay = customers['so_tay'] as List<Map<String, dynamic>>;
      final kyCuoc = customers['ky_cuoc'] as List<Map<String, dynamic>>;
      if (soTay.isEmpty && kyCuoc.isEmpty) {
        _showMessage('File sao lưu không có dữ liệu khách hàng.');
        return;
      }

      final request = await showDialog<_CloudRestoreRequest>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Khôi phục từ file?'),
          content: Text(
            'File có ${soTay.length} thuê bao trong Sổ tay và '
            '${kyCuoc.length} trạng thái thu khác Chưa thu.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Hủy'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.of(
                context,
              ).pop(const _CloudRestoreRequest(backupId: '', merge: false)),
              child: const Text('Thay toàn bộ'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(
                context,
              ).pop(const _CloudRestoreRequest(backupId: '', merge: true)),
              child: const Text('Gộp vào máy'),
            ),
          ],
        ),
      );
      if (request == null || !mounted) return;

      final restoreData = request.merge
          ? DbHelper.mergeSnapshots(
              await DbHelper.readLocalSnapshot(),
              customers,
            ).mergedData
          : customers;
      if (!request.merge) {
        await DbHelper.saveLocalSnapshotBackup(
          await DbHelper.readLocalSnapshot(),
        );
      }
      await DbHelper.applySnapshot(restoreData, replace: true);
      await _loadData();
      _showMessage(
        request.merge
            ? 'Đã gộp bản sao lưu từ file vào máy.'
            : 'Đã thay thế dữ liệu máy bằng bản sao lưu từ file.',
      );
    } on FormatException catch (error) {
      _showMessage('File sao lưu không hợp lệ: ${error.message}');
    } on Exception catch (error) {
      _showMessage('Không thể khôi phục Sổ tay: $error');
    }
  }

  Future<void> _restoreLocalSafetyBackup() async {
    try {
      final backup = await DbHelper.readLocalSnapshotBackup();
      if (backup == null) {
        _showMessage('Chưa có bản dự phòng cục bộ để khôi phục.');
        return;
      }
      if (!mounted) return;
      final soTay = backup['so_tay'] as List<Map<String, dynamic>>;
      final kyCuoc = backup['ky_cuoc'] as List<Map<String, dynamic>>;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Khôi phục bản dự phòng cục bộ?'),
          content: Text(
            'Sẽ thay dữ liệu hiện tại bằng bản gần nhất đã lưu trên máy '
            '(${soTay.length} thuê bao, ${kyCuoc.length} trạng thái thu).',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Khôi phục'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await DbHelper.restoreLocalSnapshotBackup();
      await _loadData();
      _showMessage('Đã khôi phục bản dự phòng cục bộ.');
    } on Exception catch (error) {
      _showMessage('Không thể khôi phục bản dự phòng cục bộ: $error');
    }
  }

  Future<void> _restoreCloudBackup() async {
    if (_isSyncing) return;
    try {
      final catalog = await CloudSyncService.instance.listBackups();
      if (!mounted) return;
      if (catalog.monthly.isEmpty && catalog.recent.isEmpty) {
        _showMessage(
          'Chưa có bản chốt tháng hoặc bản gần đây trên Google Drive.',
        );
        return;
      }

      final backupId = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Chọn mốc khôi phục'),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: ListView(
              children: [
                if (catalog.monthly.isNotEmpty) ...[
                  const ListTile(
                    title: Text(
                      'BẢN CHỐT THÁNG TRƯỚC',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  for (final entry in catalog.monthly)
                    ListTile(
                      leading: const Icon(Icons.calendar_month_outlined),
                      title: Text(
                        entry.id
                            .replaceFirst('monthly_', '')
                            .replaceAll('_', '/'),
                      ),
                      subtitle: Text(
                        '${entry.summary['so_tay_count'] ?? 0} thuê bao',
                      ),
                      onTap: () => Navigator.pop(context, entry.id),
                    ),
                ],
                if (catalog.recent.isNotEmpty) ...[
                  const ListTile(
                    title: Text(
                      'CÁC BẢN GẦN ĐÂY',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  for (final entry in catalog.recent)
                    ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(
                        entry.createdAt == null
                            ? 'Bản ${entry.id.substring('recent_'.length)}'
                            : DateFormat(
                                'dd/MM/yyyy HH:mm',
                              ).format(entry.createdAt!.toLocal()),
                      ),
                      subtitle: Text(
                        '${entry.summary['so_tay_count'] ?? 0} thuê bao • '
                        '${entry.summary['pending_count'] ?? 0} trạng thái thu dở',
                      ),
                      onTap: () => Navigator.pop(context, entry.id),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy'),
            ),
          ],
        ),
      );
      if (backupId == null || !mounted) return;

      final request = await showDialog<_CloudRestoreRequest>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Cách khôi phục'),
          content: const Text(
            'Gộp sẽ giữ dữ liệu chỉ có trên máy. Thay toàn bộ sẽ lưu một bản '
            'dự phòng cục bộ trước khi thay thế.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(
                context,
                _CloudRestoreRequest(backupId: backupId, merge: false),
              ),
              child: const Text('Thay toàn bộ'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                _CloudRestoreRequest(backupId: backupId, merge: true),
              ),
              child: const Text('Gộp vào máy'),
            ),
          ],
        ),
      );
      if (request == null || !mounted) return;

      setState(() => _isSyncing = true);
      await CloudSyncService.instance.restoreBackup(
        request.backupId,
        merge: request.merge,
      );
      await _loadData();
      if (mounted) setState(() => _hasCloudChanges = false);
      _showMessage(
        request.merge
            ? 'Đã gộp bản sao lưu Google Drive vào máy.'
            : 'Đã khôi phục bản Google Drive và lưu dự phòng cục bộ.',
      );
    } on Exception catch (error) {
      _showMessage('Không thể khôi phục bản sao lưu Google Drive: $error');
    } finally {
      if (mounted && _isSyncing) setState(() => _isSyncing = false);
    }
  }

  Future<void> _exportCsv() async {
    List<List<dynamic>> rows = [
      [
        'Số thuê bao',
        'Trạng thái thu',
        'Hinh Thuc',
        'Ghi Chu',
        'Họ và tên',
        'Địa chỉ TBC',
        'Số điện thoại',
        'Dịch vụ',
        'Tồn cước',
        'Tổ thu',
        'Dự kiến chặn',
        'Ngày tác động',
      ],
    ];

    String statusText(int st) {
      switch (st) {
        case 1:
          return 'Đã thu TM';
        case 2:
          return 'Đã gạch nợ cước';
        case 3:
          return 'đã gạch chưa thu';
        case 4:
          return 'Hẹn lại';
        default:
          return '';
      }
    }

    for (var r in _allData) {
      rows.add([
        r['ma_tb'],
        statusText(r['trang_thai'] ?? 0),
        r['hinh_thuc'],
        r['ghi_chu'],
        r['ho_ten'],
        r['dia_chi'],
        r['sdt'],
        r['dich_vu'],
        r['ton_cuoc'],
        r['to_thu_goc'],
        r['du_kien_chan'],
        r['ngay_cap_nhat'],
      ]);
    }

    String csvData = const ListToCsvConverter().convert(rows);
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(
            Uint8List.fromList(utf8.encode('\uFEFF$csvData')),
            mimeType: 'text/csv',
          ),
        ],
        fileNameOverrides: ['Ket_Qua_Thu_Cuoc.csv'],
        text: 'Báo cáo kết quả thu cước',
      ),
    );
  }

  Future<void> _showFilterBottomSheet() async {
    final areas =
        _allData
            .map((item) => (item['khu_vuc'] ?? '').toString().trim())
            .where((area) => area.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final areaOptions = ['Tất cả', ...areas];
    var selectedArea = _selectedArea;
    var selectedMethod = _selectedMethod;
    var onlyUrgentBlock = _onlyUrgentBlock;

    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            20 + MediaQuery.of(context).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Lọc danh sách',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 20),
                const Text(
                  'Thôn / Khu vực',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final area in areaOptions)
                      ChoiceChip(
                        label: Text(area),
                        selected: selectedArea == area,
                        selectedColor: AppColors.primary,
                        backgroundColor: AppColors.surfaceMuted,
                        side: BorderSide(
                          color: selectedArea == area
                              ? AppColors.primary
                              : AppColors.border,
                        ),
                        labelStyle: TextStyle(
                          color: selectedArea == area
                              ? Colors.white
                              : AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                        onSelected: (_) =>
                            setSheetState(() => selectedArea = area),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  'Hình thức thu',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final method in [
                      'Có đánh dấu HT',
                      'Tất cả',
                      'TT',
                      'CK',
                      'TTT',
                      'IN HÓA ĐƠN',
                      'HD',
                      'Trống',
                    ])
                      ChoiceChip(
                        label: Text(method),
                        selected: selectedMethod == method,
                        selectedColor: AppColors.primary,
                        backgroundColor: AppColors.surfaceMuted,
                        side: BorderSide(
                          color: selectedMethod == method
                              ? AppColors.primary
                              : AppColors.border,
                        ),
                        labelStyle: TextStyle(
                          color: selectedMethod == method
                              ? Colors.white
                              : AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                        onSelected: (_) =>
                            setSheetState(() => selectedMethod = method),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surfaceMuted,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    title: const Text(
                      'Chỉ hiện thuê bao sắp chặn',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    value: onlyUrgentBlock,
                    activeTrackColor: AppColors.primary,
                    onChanged: (value) =>
                        setSheetState(() => onlyUrgentBlock = value),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => setSheetState(() {
                          selectedArea = 'Tất cả';
                          selectedMethod = 'Tất cả';
                          onlyUrgentBlock = false;
                        }),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          foregroundColor: AppColors.primary,
                          side: const BorderSide(color: AppColors.primary),
                        ),
                        child: const Text('Xóa lọc'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () {
                          _applyFilters(() {
                            _selectedArea = selectedArea;
                            _selectedMethod = selectedMethod;
                            _onlyUrgentBlock = onlyUrgentBlock;
                          });
                          Navigator.of(sheetContext).pop();
                        },
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                        child: const Text('Áp dụng'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _handleMenuSelection(String action) {
    switch (action) {
      case 'quick_tag':
        _openQuickAssign();
        return;
      case 'import':
        _pickAndImportFile();
        return;
      case 'export':
        _exportCsv();
        return;
      case 'nearby':
        if (!_isLocating) _toggleNearbyMode();
        return;
      case 'radius_200':
        _setNearbyRadius(200);
        return;
      case 'radius_500':
        _setNearbyRadius(500);
        return;
      case 'radius_1000':
        _setNearbyRadius(1000);
        return;
      case 'radius_all':
        _setNearbyRadius(null);
        return;
      case 'today':
        _applyFilters(() {
          if (_selectedStatus == 99) {
            _nearbyMode = false;
            _myPos = null;
            _selectedStatus = -1;
          } else {
            _nearbyMode = false;
            _myPos = null;
            _selectedStatus = 99;
            _selectedMethod = 'Tất cả';
            _selectedArea = 'Tất cả';
          }
        });
        return;
      case 'renew':
        _showRenewalDialog();
        return;
      case 'backup':
        _exportNotebookBackup();
        return;
      case 'restore':
        _restoreNotebookBackup();
        return;
      case 'sign_out':
        _signOut();
        return;
    }
  }

  Future<void> _openQuickActions() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.88,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFFCBD5E1),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Thao tác nhanh',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Đóng',
                        onPressed: () => Navigator.pop(sheetContext),
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xFFF1F5F9),
                          foregroundColor: AppColors.textSecondary,
                        ),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 2.5,
                    children: [
                      _quickTile(
                        sheetContext,
                        title: 'Gắn nhanh HT',
                        icon: Icons.bolt_rounded,
                        color: AppColors.primary,
                        action: 'quick_tag',
                      ),
                      _quickTile(
                        sheetContext,
                        title: 'Nhập file Đầu kỳ',
                        icon: Icons.upload_file_rounded,
                        color: const Color(0xFF2563EB),
                        action: 'import',
                      ),
                      _quickTile(
                        sheetContext,
                        title: 'Xuất báo cáo',
                        icon: Icons.file_download_outlined,
                        color: const Color(0xFF059669),
                        action: 'export',
                      ),
                      _quickTile(
                        sheetContext,
                        title: _isLocating
                            ? 'Đang định vị...'
                            : _nearbyMode
                            ? 'Tắt tìm quanh đây'
                            : 'Tìm nhà quanh đây',
                        icon: Icons.near_me_outlined,
                        color: const Color(0xFF8B5CF6),
                        action: 'nearby',
                        enabled: !_isLocating,
                      ),
                    ],
                  ),
                  if (_nearbyMode) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        const Text(
                          'Bán kính:',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        _nearbyRadiusChip(sheetContext, 200, '200 m'),
                        _nearbyRadiusChip(sheetContext, 500, '500 m'),
                        _nearbyRadiusChip(sheetContext, 1000, '1 km'),
                        _nearbyRadiusChip(sheetContext, null, 'Tất cả'),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  _sheetRowItem(
                    sheetContext,
                    title: _selectedStatus == 99
                        ? 'Tắt tác động hôm nay'
                        : 'Xem tác động hôm nay',
                    icon: Icons.history_rounded,
                    color: const Color(0xFFF59E0B),
                    action: 'today',
                    badge: '$_todayActivityCount',
                    badgeColor: AppColors.primaryLight,
                    badgeTextColor: AppColors.primary,
                  ),
                  const Divider(
                    height: 18,
                    color: AppColors.border,
                    thickness: 1,
                  ),
                  _sheetRowItem(
                    sheetContext,
                    title: 'Sao lưu Sổ tay',
                    icon: Icons.cloud_upload_outlined,
                    action: 'backup',
                  ),
                  _sheetRowItem(
                    sheetContext,
                    title: 'Khôi phục Sổ tay',
                    icon: Icons.cloud_download_outlined,
                    action: 'restore',
                  ),
                  _sheetRowItem(
                    sheetContext,
                    title: 'Gia hạn bản quyền',
                    icon: Icons.verified_user_outlined,
                    action: 'renew',
                  ),
                  const SizedBox(height: 4),
                  _sheetRowItem(
                    sheetContext,
                    title: 'Đăng xuất',
                    icon: Icons.logout_rounded,
                    action: 'sign_out',
                    destructive: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    _handleMenuSelection(action);
  }

  Widget _quickTile(
    BuildContext sheetContext, {
    required String title,
    required IconData icon,
    required Color color,
    required String action,
    bool enabled = true,
  }) {
    return Material(
      color: const Color(0xFFF1F5F9),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: enabled ? () => Navigator.pop(sheetContext, action) : null,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 19, color: color),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: enabled
                        ? AppColors.textPrimary
                        : AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _nearbyRadiusChip(
    BuildContext sheetContext,
    double? radius,
    String label,
  ) {
    final selected = _radiusMeters == radius;
    return ActionChip(
      label: Text(label),
      visualDensity: VisualDensity.compact,
      side: BorderSide(
        color: selected ? AppColors.primaryLight : AppColors.border,
      ),
      backgroundColor: selected ? AppColors.primaryLight : Colors.white,
      labelStyle: TextStyle(
        color: selected ? AppColors.primary : AppColors.textSecondary,
        fontSize: 10,
        fontWeight: FontWeight.w600,
      ),
      onPressed: () => Navigator.pop(sheetContext, switch (radius) {
        200 => 'radius_200',
        500 => 'radius_500',
        1000 => 'radius_1000',
        _ => 'radius_all',
      }),
    );
  }

  Widget _sheetRowItem(
    BuildContext sheetContext, {
    required String title,
    required IconData icon,
    required String action,
    String? badge,
    Color color = AppColors.textSecondary,
    Color badgeColor = const Color(0xFFF1F5F9),
    Color badgeTextColor = AppColors.textSecondary,
    bool destructive = false,
  }) {
    final rowColor = destructive ? AppColors.primary : color;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => Navigator.pop(sheetContext, action),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 21, color: rowColor),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: destructive
                        ? AppColors.primary
                        : AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: destructive ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ),
              if (badge != null)
                Container(
                  constraints: const BoxConstraints(minWidth: 34),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: badgeTextColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _setNearbyRadius(double? meters) {
    setState(() {
      _radiusMeters = meters;
      _filteredData = _filterData(_allData);
    });
  }

  AppBar _buildAppBar() {
    final title = switch (_selectedTabIndex) {
      1 => 'Nhắc Gia Hạn',
      2 => 'Ghi Chú Đi Tuyến',
      3 => 'Tiện Ích',
      _ => 'Thu Cước',
    };
    return AppBar(
      title: Text(title),
      actions: switch (_selectedTabIndex) {
        0 => [
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                tooltip: 'Đối chiếu và đồng bộ dữ liệu với Google Drive',
                onPressed: _isSyncing ? null : _showCloudSyncDialog,
                icon: Icon(
                  _isSyncing ? Icons.cloud_sync : Icons.cloud_sync_outlined,
                ),
              ),
              if (_hasCloudChanges)
                Positioned(
                  right: 10,
                  top: 10,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Colors.amber,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            tooltip: 'Thao tác nhanh',
            onPressed: _openQuickActions,
            icon: const Icon(Icons.more_vert_rounded),
          ),
        ],
        1 => [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton.icon(
              onPressed: _showRenewalEditor,
              icon: const Icon(
                Icons.add_rounded,
                color: Colors.white,
                size: 18,
              ),
              label: const Text(
                'Thêm',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: TextButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
        2 => [
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                tooltip: 'Đồng bộ Google Tasks',
                onPressed: _isTaskNotesSyncing
                    ? null
                    : () => _taskNotesKey.currentState?.syncNow(),
                icon: Icon(
                  _isTaskNotesSyncing ? Icons.sync : Icons.cloud_sync_outlined,
                ),
              ),
              if (_taskNotesPendingCount > 0)
                Positioned(
                  right: 10,
                  top: 10,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Colors.amber,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton.icon(
              onPressed: () => _taskNotesKey.currentState?.addTask(),
              icon: const Icon(
                Icons.add_rounded,
                color: Colors.white,
                size: 18,
              ),
              label: const Text(
                'Thêm việc',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: TextButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
        _ => const [],
      },
    );
  }

  Widget _buildSummaryCard() {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          _summaryItem('Tiền mặt cầm', _cashTotal, AppColors.success),
          Container(width: 1, height: 32, color: AppColors.border),
          _summaryItem('Đã gạch nợ', _debtTotal, Colors.blue.shade600),
          Container(width: 1, height: 32, color: AppColors.border),
          _summaryItem('Gạch chưa thu', _writtenOffTotal, AppColors.warning),
        ],
      ),
    );
  }

  Widget _summaryItem(String label, int value, Color color) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          AnimatedMoneyText(
            value: value,
            formatter: currencyFmt.format,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchAndFilter() {
    final hasActiveFilters =
        _selectedArea != 'Tất cả' ||
        _selectedMethod != 'Có đánh dấu HT' ||
        _onlyUrgentBlock;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              decoration: InputDecoration(
                hintText: 'Tìm tên, mã account, SĐT, ghi chú...',
                hintStyle: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
                fillColor: Colors.white,
                prefixIcon: const Icon(
                  Icons.search,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchDebounce?.cancel();
                          _searchController.clear();
                          _applyFilters(() => _searchQuery = '');
                        },
                      )
                    : null,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: _showFilterBottomSheet,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: 48,
              width: 48,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  const Icon(
                    Icons.tune_rounded,
                    color: AppColors.textPrimary,
                    size: 19,
                  ),
                  if (hasActiveFilters)
                    Positioned(
                      right: 7,
                      top: 7,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<CustomerSortOrder>(
            tooltip: 'Sắp xếp',
            onSelected: (order) =>
                _applyFilters(() => _customerSortOrder = order),
            itemBuilder: (context) => [
              _sortMenuItem(CustomerSortOrder.defaultOrder, 'Mặc định'),
              _sortMenuItem(
                CustomerSortOrder.amountHighToLow,
                'Số tiền: cao → thấp',
              ),
              _sortMenuItem(
                CustomerSortOrder.amountLowToHigh,
                'Số tiền: thấp → cao',
              ),
              _sortMenuItem(
                CustomerSortOrder.blockDateEarliest,
                'Ngày chặn: sớm nhất',
              ),
            ],
            child: Container(
              height: 48,
              width: 48,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  Icon(
                    Icons.sort_rounded,
                    color: _customerSortOrder == CustomerSortOrder.defaultOrder
                        ? AppColors.textPrimary
                        : AppColors.primary,
                    size: 20,
                  ),
                  if (_customerSortOrder != CustomerSortOrder.defaultOrder)
                    Positioned(
                      right: 7,
                      top: 7,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<CustomerSortOrder> _sortMenuItem(
    CustomerSortOrder order,
    String label,
  ) {
    final isSelected = _customerSortOrder == order;
    return PopupMenuItem(
      value: order,
      child: Row(
        children: [
          Expanded(child: Text(label)),
          if (isSelected)
            const Icon(Icons.check_rounded, color: AppColors.primary),
        ],
      ),
    );
  }

  Widget _buildUtilitiesTab() {
    final user = FirebaseAuth.instance.currentUser;
    final displayName = user?.displayName?.trim();
    final email = user?.email?.trim();
    final profileLabel = displayName?.isNotEmpty == true
        ? displayName!
        : 'Tài khoản đang đăng nhập';
    final profileInitial = displayName?.isNotEmpty == true
        ? displayName![0].toUpperCase()
        : email?.isNotEmpty == true
        ? email![0].toUpperCase()
        : 'T';
    final actions =
        <
          ({
            IconData icon,
            String title,
            String subtitle,
            Color color,
            VoidCallback onTap,
          })
        >[
          (
            icon: Icons.sell_outlined,
            title: 'Gắn nhanh hình thức',
            subtitle: 'TT / CK / HD hàng loạt',
            color: AppColors.primary,
            onTap: () => unawaited(_openQuickAssign()),
          ),
          (
            icon: Icons.file_upload_outlined,
            title: 'Nạp dữ liệu',
            subtitle: 'Excel hoặc CSV',
            color: AppColors.success,
            onTap: () => unawaited(_pickAndImportFile()),
          ),
          (
            icon: Icons.summarize_outlined,
            title: 'Xuất báo cáo',
            subtitle: 'Danh sách thu cước',
            color: Colors.blue,
            onTap: () => unawaited(_exportCsv()),
          ),
          (
            icon: Icons.cloud_sync_outlined,
            title: 'Đồng bộ Google Drive',
            subtitle: _isSyncing ? 'Đang đồng bộ...' : 'Đối chiếu và sao lưu',
            color: Colors.purple,
            onTap: () => unawaited(_showCloudSyncDialog()),
          ),
          (
            icon: Icons.backup_outlined,
            title: 'Sao lưu Sổ tay',
            subtitle: 'Lưu bản JSON',
            color: Colors.teal,
            onTap: () => unawaited(_exportNotebookBackup()),
          ),
          (
            icon: Icons.settings_backup_restore_outlined,
            title: 'Khôi phục Sổ tay',
            subtitle: 'Từ file sao lưu',
            color: Colors.orange,
            onTap: () => unawaited(_restoreNotebookBackup()),
          ),
          (
            icon: Icons.my_location_outlined,
            title: _nearbyMode ? 'Tắt tìm quanh đây' : 'Tìm nhà quanh đây',
            subtitle: _nearbyMode ? 'Đang bật' : 'Dựa trên vị trí GPS',
            color: Colors.green,
            onTap: () => unawaited(_toggleNearbyMode()),
          ),
          (
            icon: Icons.verified_user_outlined,
            title: 'Gia hạn bản quyền',
            subtitle: 'Tài khoản ứng dụng',
            color: Colors.indigo,
            onTap: () => unawaited(_showRenewalDialog()),
          ),
        ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 96),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 50,
                height: 50,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  profileInitial,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profileLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${email?.isNotEmpty == true ? email : 'Thu Cước'}'
                      ' • Thu Cước Việt',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const Padding(
          padding: EdgeInsets.only(bottom: 10),
          child: Text(
            'CÔNG CỤ',
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
        ),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          childAspectRatio: 1.3,
          children: [
            for (final action in actions)
              _buildUtilityCard(
                icon: action.icon,
                title: action.title,
                subtitle: action.subtitle,
                color: action.color,
                onTap: action.onTap,
              ),
          ],
        ),
        const SizedBox(height: 18),
        OutlinedButton.icon(
          onPressed: _isSigningOut ? null : () => unawaited(_signOut()),
          icon: const Icon(Icons.logout_rounded),
          label: const Text('Đăng xuất'),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.primary,
            minimumSize: const Size(double.infinity, 48),
            side: const BorderSide(color: AppColors.border),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildUtilityCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
  }) {
    return TactileScale(
      onTap: onTap,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, size: 19, color: color),
              ),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 10,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingBottomNavigationBar() {
    final destinations = [
      (
        label: 'Thu cước',
        icon: Icons.receipt_long_outlined,
        activeIcon: Icons.receipt_long_rounded,
        badge: 0,
      ),
      (
        label: 'Gia hạn',
        icon: Icons.event_repeat_outlined,
        activeIcon: Icons.event_repeat_rounded,
        badge: _urgentRenewalCount,
      ),
      (
        label: 'Ghi chú',
        icon: Icons.sticky_note_2_outlined,
        activeIcon: Icons.sticky_note_2_rounded,
        badge: 0,
      ),
      (
        label: 'Tiện ích',
        icon: Icons.grid_view_outlined,
        activeIcon: Icons.grid_view_rounded,
        badge: 0,
      ),
    ];

    return SafeArea(
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(32),
          border: Border.all(color: AppColors.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(20),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            for (var index = 0; index < destinations.length; index++)
              Expanded(
                child: _buildNavigationDestination(
                  index: index,
                  label: destinations[index].label,
                  icon: destinations[index].icon,
                  activeIcon: destinations[index].activeIcon,
                  badge: destinations[index].badge,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavigationDestination({
    required int index,
    required String label,
    required IconData icon,
    required IconData activeIcon,
    required int badge,
  }) {
    final selected = _selectedTabIndex == index;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: TactileScale(
        onTap: () => setState(() => _selectedTabIndex = index),
        child: AnimatedContainer(
          duration: AppMotion.duration,
          curve: AppMotion.curve,
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: AppMotion.duration,
                curve: AppMotion.curve,
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: selected ? AppColors.primaryLight : Colors.transparent,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      selected ? activeIcon : icon,
                      size: 20,
                      color: selected
                          ? AppColors.primary
                          : AppColors.textSecondary,
                    ),
                    if (badge > 0)
                      Positioned(
                        right: -9,
                        top: -6,
                        child: Container(
                          constraints: const BoxConstraints(
                            minWidth: 15,
                            minHeight: 15,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '$badge',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 8,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? AppColors.primary : AppColors.textSecondary,
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = switch (_selectedTabIndex) {
      1 => _buildRenewalBody(),
      2 => _buildTaskNotesTab(),
      3 => _buildUtilitiesTab(),
      _ => _buildBillingBody(),
    };

    return Scaffold(
      extendBody: true,
      appBar: _buildAppBar(),
      body: SmoothTabTransition(tabKey: _selectedTabIndex, child: body),
      bottomNavigationBar: _buildFloatingBottomNavigationBar(),
    );
  }

  Widget _buildBillingBody() {
    final soDaThuTienMat = _cashCustomerCount;
    final soTacDongHomNay = _todayActivityCount;

    return Column(
      children: [
        _buildSummaryCard(),
        _buildSearchAndFilter(),

        // 4. BỘ LỌC TRẠNG THÁI THU (CÓ TAB TÁC ĐỘNG HÔM NAY)
        SizedBox(
          height: 46,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            children: [
              _buildStatusFilterChip(99, 'Hôm nay ($soTacDongHomNay)'),
              _buildStatusFilterChip(-1, 'Tất cả (${_allData.length})'),
              _buildStatusFilterChip(0, 'Chưa thu'),
              _buildStatusFilterChip(1, 'Đã thu TM ($soDaThuTienMat)'),
              _buildStatusFilterChip(2, 'Đã gạch nợ cước'),
              _buildStatusFilterChip(3, 'Đã gạch chưa thu'),
              _buildStatusFilterChip(4, 'Hẹn lại'),
            ],
          ),
        ),

        // 5. DANH SÁCH THẺ KHÁCH HÀNG
        Expanded(
          child: _filteredData.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: _allData.isEmpty
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.inbox_outlined,
                                size: 44,
                                color: AppColors.textSecondary,
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                'Chưa có dữ liệu thu cước.',
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: _openQuickAssign,
                                icon: const Icon(Icons.upload_file_rounded),
                                label: const Text('Nạp file Đầu kỳ ngay'),
                              ),
                            ],
                          )
                        : Text(
                            'Không có thuê bao nào khớp bộ lọc hiện tại.\n(Đang lọc: Hình thức = "$_selectedMethod").\nBấm chọn "Tất cả" nếu muốn xem toàn bộ thuê bao.',
                            textAlign: TextAlign.center,
                          ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(top: 4, bottom: 96),
                  itemCount: _filteredData.length,
                  addAutomaticKeepAlives: false,
                  itemBuilder: (context, index) {
                    final customer = _filteredData[index];
                    final distance = customer['_distanceMeters'] as double?;
                    final account = customer['ma_tb'].toString();
                    return StaggeredSlideIn(
                      key: ValueKey(account),
                      index: index,
                      child: CustomerCard(
                        customer: customer,
                        today: _todayStr,
                        distanceLabel: distance == null
                            ? null
                            : _formatDistance(distance),
                        onCopyAccount: () => _copyText('Account', account),
                        onPhone: () => _showPhoneActions(customer),
                        onStatus: (status) => _updateStatus(account, status),
                        onSaveLocation: () => _saveCustomerLocation(customer),
                        onOpenMaps: () => _openCustomerMaps(customer),
                        onEdit: () => _editNoteAndMethod(customer),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  int? _daysLeftForRenewal(Map<String, dynamic> renewal) =>
      DbHelper.renewalDaysLeft(renewal['ngay_het_han'] as String);

  int get _urgentRenewalCount => _renewals.where((renewal) {
    final daysLeft = _daysLeftForRenewal(renewal);
    return daysLeft != null && daysLeft <= 30;
  }).length;

  List<Map<String, dynamic>> get _visibleRenewals {
    final query = normalizeSearchText(_renewalSearchQuery);
    return _renewals
        .where((renewal) {
          final daysLeft = _daysLeftForRenewal(renewal);
          if (daysLeft == null) return false;
          final matchesFilter = switch (_renewalFilter) {
            'expired' => daysLeft < 0,
            'expiring' => daysLeft >= 0 && daysLeft <= 30,
            'active' => daysLeft > 30,
            _ => true,
          };
          if (!matchesFilter) return false;
          if (query.isEmpty) return true;
          final searchable = normalizeSearchText(
            [
              renewal['ho_ten'],
              renewal['ma_tb'],
              renewal['sdt'],
              renewal['dia_chi'],
              renewal['ghi_chu'],
            ].map((value) => value?.toString() ?? '').join(' '),
          );
          return searchable.contains(query);
        })
        .toList(growable: false);
  }

  Widget _buildRenewalBody() {
    final expiredCount = _renewals.where((renewal) {
      final days = _daysLeftForRenewal(renewal);
      return days != null && days < 0;
    }).length;
    final expiringCount = _renewals.where((renewal) {
      final days = _daysLeftForRenewal(renewal);
      return days != null && days >= 0 && days <= 30;
    }).length;
    final activeCount = _renewals.length - expiredCount - expiringCount;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
          child: Row(
            children: [
              Expanded(
                child: _renewalSummaryCard(
                  label: 'Sắp hết hạn',
                  count: expiringCount,
                  icon: Icons.schedule_rounded,
                  color: AppColors.warning,
                  filter: 'expiring',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _renewalSummaryCard(
                  label: 'Đã hết hạn',
                  count: expiredCount,
                  icon: Icons.event_busy_rounded,
                  color: AppColors.primary,
                  filter: 'expired',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _renewalSummaryCard(
                  label: 'Còn hạn',
                  count: activeCount,
                  icon: Icons.verified_rounded,
                  color: AppColors.success,
                  filter: 'active',
                ),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              _renewalFilterChip('all', 'Tất cả (${_renewals.length})'),
              _renewalFilterChip('expiring', 'Sắp hết ($expiringCount)'),
              _renewalFilterChip('expired', 'Đã hết ($expiredCount)'),
              _renewalFilterChip('active', 'Còn hạn ($activeCount)'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 5, 14, 8),
          child: TextField(
            controller: _renewalSearchController,
            onChanged: (value) => setState(() => _renewalSearchQuery = value),
            decoration: InputDecoration(
              hintText: 'Tìm tên, account, số điện thoại...',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _renewalSearchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Xóa tìm kiếm',
                      onPressed: () {
                        _renewalSearchController.clear();
                        setState(() => _renewalSearchQuery = '');
                      },
                      icon: const Icon(Icons.close_rounded),
                    ),
              isDense: true,
            ),
          ),
        ),
        Expanded(
          child: _visibleRenewals.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _renewals.isEmpty
                              ? Icons.event_available_outlined
                              : Icons.search_off_rounded,
                          size: 44,
                          color: AppColors.textSecondary,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _renewals.isEmpty
                              ? 'Chưa có khách hàng gia hạn.'
                              : 'Không tìm thấy khách hàng phù hợp.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        if (_renewals.isEmpty) ...[
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _showRenewalEditor,
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Thêm khách gia hạn'),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(top: 4, bottom: 96),
                  itemCount: _visibleRenewals.length,
                  itemBuilder: (context, index) {
                    final renewal = _visibleRenewals[index];
                    return StaggeredSlideIn(
                      key: ValueKey(renewal['id'] ?? renewal['ma_tb']),
                      index: index,
                      child: _buildRenewalCard(renewal),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _renewalSummaryCard({
    required String label,
    required int count,
    required IconData icon,
    required Color color,
    required String filter,
  }) {
    final selected = _renewalFilter == filter;
    return Material(
      color: selected ? color.withValues(alpha: 0.1) : Colors.white,
      borderRadius: BorderRadius.circular(15),
      child: InkWell(
        onTap: () => setState(() => _renewalFilter = filter),
        borderRadius: BorderRadius.circular(15),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: selected
                  ? color.withValues(alpha: 0.45)
                  : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(height: 7),
              Text(
                '$count',
                style: TextStyle(
                  color: color,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _renewalFilterChip(String value, String label) {
    final selected = _renewalFilter == value;
    return Padding(
      padding: const EdgeInsets.only(right: 7),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _renewalFilter = value),
        selectedColor: AppColors.primaryLight,
        labelStyle: TextStyle(
          color: selected ? AppColors.primary : AppColors.textSecondary,
          fontSize: 11,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
        side: BorderSide(
          color: selected ? AppColors.primaryLight : AppColors.border,
        ),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildRenewalCard(Map<String, dynamic> renewal) {
    final daysLeft = _daysLeftForRenewal(renewal)!;
    final color = daysLeft < 0
        ? AppColors.primary
        : daysLeft <= 30
        ? AppColors.warning
        : AppColors.success;
    final statusBackground = daysLeft < 0
        ? AppColors.primaryLight
        : daysLeft <= 30
        ? AppColors.warningSoft
        : AppColors.successSoft;
    final status = daysLeft < 0
        ? 'Quá hạn ${-daysLeft} ngày'
        : daysLeft == 0
        ? 'Hết hạn hôm nay'
        : 'Còn $daysLeft ngày';
    final renewalDate = DateFormat(
      'dd/MM/yyyy',
    ).format(DateTime.parse(renewal['ngay_gia_han'] as String));
    final expiryDate = DateFormat(
      'dd/MM/yyyy',
    ).format(DateTime.parse(renewal['ngay_het_han'] as String));
    final phone = (renewal['sdt'] ?? '').toString().trim();
    final address = (renewal['dia_chi'] ?? '').toString().trim();
    final note = (renewal['ghi_chu'] ?? '').toString().trim();

    return Card(
      color: Colors.white,
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (renewal['ho_ten'] ?? '').toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 5),
                      InkWell(
                        onTap: () =>
                            _copyText('Account', renewal['ma_tb'].toString()),
                        child: Text(
                          'Account: ${renewal['ma_tb']}',
                          style: const TextStyle(
                            color: AppColors.primary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: statusBackground,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    status,
                    style: TextStyle(
                      color: color,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.surfaceMuted,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Ngày gia hạn',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                        Text(
                          '$renewalDate · ${renewal['so_thang']} tháng',
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Ngày hết hạn',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                        Text(
                          expiryDate,
                          style: TextStyle(
                            color: daysLeft <= 30
                                ? color
                                : AppColors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (phone.isNotEmpty || address.isNotEmpty || note.isNotEmpty) ...[
              const SizedBox(height: 8),
              if (phone.isNotEmpty)
                Row(
                  children: [
                    const Icon(
                      Icons.phone_outlined,
                      size: 14,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      phone,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              if (address.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.location_on_outlined,
                        size: 14,
                        color: AppColors.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          address,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (note.isNotEmpty)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warningSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.sticky_note_2_outlined,
                        size: 14,
                        color: AppColors.warningText,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          note,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.warningText,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const Divider(height: 18),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: () => _continueRenewal(renewal),
                    icon: const Icon(Icons.autorenew_rounded, size: 17),
                    label: const Text('Gia hạn tiếp'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                  ),
                ),
                if (phone.isNotEmpty)
                  IconButton(
                    tooltip: 'Gọi hoặc sao chép số',
                    onPressed: () => _showRenewalPhoneActions(renewal),
                    icon: const Icon(Icons.call_outlined),
                    color: AppColors.success,
                    visualDensity: VisualDensity.compact,
                  ),
                IconButton(
                  tooltip: 'Sửa thông tin',
                  onPressed: () => _showRenewalEditor(renewal: renewal),
                  icon: const Icon(Icons.edit_outlined),
                  color: AppColors.textSecondary,
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: 'Xóa khách',
                  onPressed: () => _confirmDeleteRenewal(renewal),
                  icon: const Icon(Icons.delete_outline_rounded),
                  color: AppColors.primary,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusFilterChip(int statusVal, String label) {
    final selected = _selectedStatus == statusVal;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: selected ? AppColors.primary : Colors.white,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? AppColors.primary : AppColors.border,
          ),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => _applyFilters(() {
            if (_nearbyMode && statusVal != 0) {
              _nearbyMode = false;
              _myPos = null;
            }
            _selectedStatus = statusVal;
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : AppColors.textSecondary,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CloudRestoreRequest {
  const _CloudRestoreRequest({required this.backupId, required this.merge});

  final String backupId;
  final bool merge;
}

enum _CloudSyncChoice { cancel, merge, useDeviceCycle, useDriveCycle }

class _RenewalEditorSheet extends StatefulWidget {
  const _RenewalEditorSheet({
    required this.initialRenewal,
    required this.initialDate,
    required this.onSave,
  });

  final Map<String, dynamic>? initialRenewal;
  final DateTime? initialDate;
  final Future<void> Function(Map<String, dynamic> values) onSave;

  @override
  State<_RenewalEditorSheet> createState() => _RenewalEditorSheetState();
}

class _RenewalEditorSheetState extends State<_RenewalEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _accountController;
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _addressController;
  late final TextEditingController _noteController;
  late final TextEditingController _monthsController;
  late DateTime _renewalDate;
  bool _isSaving = false;

  Map<String, dynamic>? get _renewal => widget.initialRenewal;

  int? get _months => int.tryParse(_monthsController.text.trim());

  DateTime? get _expiryPreview {
    final months = _months;
    if (months == null || months <= 0) return null;
    return DbHelper.addRenewalMonths(_renewalDate, months);
  }

  @override
  void initState() {
    super.initState();
    final renewal = _renewal;
    final now = DateTime.now();
    final storedDate = renewal?['ngay_gia_han'] as String?;
    final initialDate =
        widget.initialDate ??
        (storedDate == null ? now : DateTime.parse(storedDate));
    _renewalDate = DateTime(
      initialDate.year,
      initialDate.month,
      initialDate.day,
    );
    _accountController = TextEditingController(
      text: (renewal?['ma_tb'] ?? '').toString(),
    );
    _nameController = TextEditingController(
      text: (renewal?['ho_ten'] ?? '').toString(),
    );
    _phoneController = TextEditingController(
      text: (renewal?['sdt'] ?? '').toString(),
    );
    _addressController = TextEditingController(
      text: (renewal?['dia_chi'] ?? '').toString(),
    );
    _noteController = TextEditingController(
      text: (renewal?['ghi_chu'] ?? '').toString(),
    );
    _monthsController = TextEditingController(
      text: (renewal?['so_thang'] ?? 6).toString(),
    );
  }

  @override
  void dispose() {
    _accountController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _noteController.dispose();
    _monthsController.dispose();
    super.dispose();
  }

  Future<void> _selectRenewalDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _renewalDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: 'Chọn ngày gia hạn',
      cancelText: 'Hủy',
      confirmText: 'Chọn ngày',
    );
    if (selected == null || !mounted) return;
    setState(() {
      _renewalDate = DateTime(selected.year, selected.month, selected.day);
    });
  }

  Future<void> _save() async {
    if (_isSaving || !(_formKey.currentState?.validate() ?? false)) return;
    final months = _months;
    if (months == null || months <= 0) return;
    setState(() => _isSaving = true);
    try {
      await widget.onSave({
        'id': _renewal?['id']?.toString(),
        'ma_tb': _accountController.text.trim(),
        'ho_ten': _nameController.text.trim(),
        'sdt': _phoneController.text.trim(),
        'dia_chi': _addressController.text.trim(),
        'ghi_chu': _noteController.text.trim(),
        'ngay_gia_han': _renewalDate,
        'so_thang': months,
      });
      if (mounted) Navigator.of(context).pop(true);
    } on StateError catch (error) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Không thể lưu gia hạn: $error')));
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Không thể lưu gia hạn: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final expiry = _expiryPreview;
    final daysLeft = expiry == null
        ? null
        : DbHelper.renewalDaysLeft(
            '${expiry.year.toString().padLeft(4, '0')}-'
            '${expiry.month.toString().padLeft(2, '0')}-'
            '${expiry.day.toString().padLeft(2, '0')}',
          );
    final previewColor = daysLeft == null
        ? AppColors.textSecondary
        : daysLeft < 0
        ? AppColors.primary
        : daysLeft <= 30
        ? AppColors.warning
        : AppColors.success;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.border,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  _renewal == null ? 'Thêm khách gia hạn' : 'Sửa gia hạn',
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _nameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Tên khách hàng *',
                    prefixIcon: Icon(Icons.person_outline_rounded),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Nhập tên khách hàng'
                      : null,
                ),
                const SizedBox(height: 11),
                TextFormField(
                  controller: _accountController,
                  decoration: const InputDecoration(
                    labelText: 'Mã Account *',
                    prefixIcon: Icon(Icons.badge_outlined),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Nhập mã Account'
                      : null,
                ),
                const SizedBox(height: 11),
                TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Số điện thoại (tùy chọn)',
                    prefixIcon: Icon(Icons.phone_outlined),
                  ),
                ),
                const SizedBox(height: 11),
                TextFormField(
                  controller: _addressController,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Địa chỉ (tùy chọn)',
                    prefixIcon: Icon(Icons.location_on_outlined),
                  ),
                ),
                const SizedBox(height: 11),
                InkWell(
                  onTap: _selectRenewalDate,
                  borderRadius: BorderRadius.circular(14),
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Ngày gia hạn',
                      prefixIcon: Icon(Icons.calendar_month_outlined),
                    ),
                    child: Text(
                      DateFormat('dd/MM/yyyy').format(_renewalDate),
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Thời hạn gia hạn',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 7),
                Wrap(
                  spacing: 7,
                  children: [3, 6, 12].map((months) {
                    final selected = _months == months;
                    return ChoiceChip(
                      label: Text('$months tháng'),
                      selected: selected,
                      selectedColor: AppColors.primaryLight,
                      labelStyle: TextStyle(
                        color: selected
                            ? AppColors.primary
                            : AppColors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                      side: BorderSide(
                        color: selected
                            ? AppColors.primaryLight
                            : AppColors.border,
                      ),
                      onSelected: (_) {
                        setState(() => _monthsController.text = '$months');
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _monthsController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  maxLength: 4,
                  decoration: const InputDecoration(
                    labelText: 'Số tháng khác',
                    suffixText: 'tháng',
                    counterText: '',
                  ),
                  onChanged: (_) => setState(() {}),
                  validator: (value) {
                    final months = int.tryParse(value?.trim() ?? '');
                    if (months == null || months <= 0) {
                      return 'Nhập số tháng lớn hơn 0';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 9),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: previewColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: previewColor.withValues(alpha: 0.22),
                    ),
                  ),
                  child: expiry == null
                      ? const Text('Nhập số tháng để xem ngày hết hạn.')
                      : Row(
                          children: [
                            const Icon(
                              Icons.event_available_rounded,
                              color: AppColors.textSecondary,
                              size: 19,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Hết hạn ${DateFormat('dd/MM/yyyy').format(expiry)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              daysLeft == null
                                  ? ''
                                  : daysLeft < 0
                                  ? 'Quá hạn ${-daysLeft} ngày'
                                  : 'Còn $daysLeft ngày',
                              style: TextStyle(
                                color: previewColor,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _noteController,
                  textCapitalization: TextCapitalization.sentences,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Ghi chú (tùy chọn)',
                    prefixIcon: Icon(Icons.notes_rounded),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _isSaving ? null : _save,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(_isSaving ? 'Đang lưu...' : 'Lưu gia hạn'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ImportConfirmation {
  const _ImportConfirmation({required this.amountsInThousands});

  final bool amountsInThousands;
}

class _CloudSyncDialog extends StatelessWidget {
  const _CloudSyncDialog({required this.preview});

  final MergePreview preview;

  @override
  Widget build(BuildContext context) {
    final localCycle = preview.localSnapshot?['billing_cycle']?.toString();
    final driveCycle = preview.cloudSnapshot?['billing_cycle']?.toString();
    return AlertDialog(
      title: Text(
        preview.hasBillingCycleMismatch
            ? 'Khác kỳ cước - không thể gộp'
            : 'Đối chiếu trước khi đồng bộ',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (preview.hasBillingCycleMismatch) ...[
              Text(
                'Kỳ trên máy: ${localCycle ?? 'không xác định'}\n'
                'Kỳ trên Drive: ${driveCycle ?? 'không xác định'}\n\n'
                'Để tránh trộn dữ liệu khác tháng, hãy chọn một kỳ làm dữ liệu '
                'chuẩn. Lựa chọn sẽ thay thế dữ liệu trên cả máy và Drive.',
              ),
              const SizedBox(height: 12),
            ],
            if (preview.clockWarning != null) ...[
              Text(
                preview.clockWarning!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              'Máy: ${preview.localCustomerCount} thuê bao, '
              '${preview.localRenewalCount} bản ghi gia hạn\n'
              'Google Drive: ${preview.cloudCustomerCount} thuê bao, '
              '${preview.cloudRenewalCount} bản ghi gia hạn',
            ),
            const SizedBox(height: 12),
            Text(
              '+ Thêm mới từ máy/Drive: ${preview.addedCount}\n'
              '~ Thay đổi hình thức: ${preview.changedList.length}\n'
              '✓ Giữ khách thu dở dang: ${preview.preservedPendingCount}',
            ),
            if (preview.changedList.isNotEmpty) ...[
              const Divider(height: 24),
              const Text(
                'Các hình thức thay đổi:',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              for (final change in preview.changedList.take(8))
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${change['ma_tb']}: '
                    '${(change['old_hinh_thuc'] as String).isEmpty ? '(trống)' : change['old_hinh_thuc']}'
                    ' → '
                    '${(change['new_hinh_thuc'] as String).isEmpty ? '(trống)' : change['new_hinh_thuc']}',
                  ),
                ),
              if (preview.changedList.length > 8)
                Text('...và ${preview.changedList.length - 8} thay đổi khác'),
            ],
            const SizedBox(height: 12),
            const Text(
              'Xác nhận sẽ lưu một bản JSON thống nhất lên Google Drive và cập nhật '
              'dữ liệu trên máy.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _CloudSyncChoice.cancel),
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            preview.hasBillingCycleMismatch
                ? _CloudSyncChoice.useDeviceCycle
                : _CloudSyncChoice.merge,
          ),
          child: Text(
            preview.hasBillingCycleMismatch
                ? 'Dùng kỳ trên máy'
                : 'Xác nhận đồng bộ',
          ),
        ),
        if (preview.hasBillingCycleMismatch)
          FilledButton.tonal(
            onPressed: () =>
                Navigator.pop(context, _CloudSyncChoice.useDriveCycle),
            child: const Text('Dùng kỳ trên Drive'),
          ),
      ],
    );
  }
}
