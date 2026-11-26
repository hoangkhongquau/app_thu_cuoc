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
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/db_helper.dart';
import '../services/auth_license_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/excel_parser.dart';
import '../services/search_normalizer.dart';
import '../theme/app_theme.dart';
import '../widgets/customer_card.dart';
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
  int _soTayCount = 0;
  int _cashTotal = 0;
  int _debtTotal = 0;
  int _writtenOffTotal = 0;
  int _cashCustomerCount = 0;
  int _todayActivityCount = 0;
  bool _hasCloudChanges = false;
  bool _isSyncing = false;
  bool _isSigningOut = false;
  bool _nearbyMode = false;
  bool _isLocating = false;
  Position? _myPos;
  double? _radiusMeters = 500;
  int _statusBeforeNearby = -1;

  String _searchQuery = '';
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _selectedArea = 'Tất cả';
  String _selectedMethod =
      'Có đánh dấu HT'; // Mặc định lọc khách có đánh dấu TT/CK/HD...
  int _selectedStatus =
      -1; // -1: Tất cả, 99: Tác động hôm nay, 0: Chưa thu, 1: Đã thu TM, 2: Đã gạch nợ cước, 3: Đã gạch chưa thu, 4: Hẹn lại
  bool _onlyUrgentBlock = false;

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
    }
    return filtered;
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
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (!mounted) return;
    _updateCustomerInMemory(item['ma_tb'].toString(), {
      'latitude': position.latitude,
      'longitude': position.longitude,
    });
    await CloudSyncService.instance.markLocalChanged();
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
    };

    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final timeStr = DateFormat('HH:mm').format(now);
    final changes = <String, Object?>{
      'trang_thai': newStatus,
      'ngay_cap_nhat': newStatus == 0 ? '' : today,
      'gio_cap_nhat': newStatus == 0 ? '' : timeStr,
    };

    _updateCustomerInMemory(maTb, changes);

    try {
      final database = await DbHelper.db;
      final updatedRows = await database.update(
        'khach_hang',
        changes,
        where: 'user_id = ? AND ma_tb = ?',
        whereArgs: [DbHelper.currentUserId, maTb],
      );
      if (!mounted) return;
      if (updatedRows == 0) {
        _updateCustomerInMemory(maTb, previousValues);
        _showMessage('Không tìm thấy thuê bao $maTb để cập nhật.');
        return;
      }

      _updateCustomerInMemory(maTb, const {}, removeIfNoLongerActive: true);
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
      final message = name.isEmpty
          ? 'Kính nhờ quý khách thanh toán cước còn tồn $amount. Xin cảm ơn.'
          : 'Kính nhờ $name thanh toán cước còn tồn $amount. Xin cảm ơn.';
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
    late final CloudSyncSnapshot snapshot;
    try {
      snapshot = await CloudSyncService.instance.getSnapshot();
    } on Exception catch (error) {
      _showMessage('Không thể kiểm tra dữ liệu đồng bộ: $error');
      return;
    }
    if (!mounted) return;

    final request = await showDialog<_CloudSyncRequest>(
      context: context,
      builder: (context) => _CloudSyncDialog(snapshot: snapshot),
    );
    if (request == null || !mounted) return;

    setState(() => _isSyncing = true);
    try {
      if (request.action == _CloudSyncAction.upload) {
        await CloudSyncService.instance.upload();
        final hasPendingChanges = await CloudSyncService.instance
            .hasPendingChanges();
        if (mounted) setState(() => _hasCloudChanges = hasPendingChanges);
        _showMessage('Đã đẩy Sổ tay lên mây.');
      } else {
        await CloudSyncService.instance.download(merge: request.merge);
        await _loadData();
        _showMessage(
          request.merge
              ? 'Đã gộp dữ liệu Sổ tay từ mây vào máy.'
              : 'Đã thay thế Sổ tay trên máy bằng dữ liệu từ mây.',
        );
      }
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

    // Cập nhật đồng thời vào bảng hiện tại và Sổ tay vĩnh viễn
    await database.update(
      'khach_hang',
      {'hinh_thuc': result.method, 'ghi_chu': result.note, 'co_thay_doi': 1},
      where: 'user_id = ? AND ma_tb = ?',
      whereArgs: [DbHelper.currentUserId, maTb],
    );
    await database.insert('so_tay_khach_hang', {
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
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await CloudSyncService.instance.markLocalChanged();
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
    // Hỏi người dùng loại file muốn nạp: Đầu kỳ hay Tồn cước hàng ngày
    final bool? isTonCuoc = await showDialog<bool>(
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
              '• File Đầu Kỳ / File Cũ: Nạp toàn bộ danh sách và tự động học các cột Hình thức, Ghi chú lưu vào Sổ tay.\n'
              '• File Tồn Cước Hàng Ngày: Cập nhật tồn cước mới, tự động loại ra các thuê bao đã thu xong trên hệ thống.',
              style: TextStyle(fontSize: 13.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Hủy'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Nạp Đầu Kỳ / Học File Cũ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Nạp Tồn Cước Ngày'),
          ),
        ],
      ),
    );

    if (isTonCuoc == null) return;

    final selectedFile = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (selectedFile != null) {
      if (!mounted) return;
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (context) => const AlertDialog(
            content: Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 20),
                Expanded(child: Text('Đang đọc và nạp file...')),
              ],
            ),
          ),
        ),
      );
      ImportResult? importResult;
      String? importError;
      try {
        final bytes = await selectedFile.readAsBytes();
        final sheets = await ExcelParser.parseFileToSheets(
          selectedFile.name,
          bytes,
        );
        importResult = await DbHelper.importRowsList(
          sheets,
          isTonCuocFile: isTonCuoc,
        );
        await CloudSyncService.instance.markLocalChanged();
        await _loadData();
      } on Exception catch (error) {
        importError = error.toString();
      } finally {
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
      }
      if (!mounted) return;
      if (importError != null) {
        _showMessage('Không thể nạp file: $importError');
        return;
      }
      if (importResult == null) return;
      if (importResult.missingFrequentCustomers.isNotEmpty) {
        await _showMissingFrequentCustomers(
          importResult.missingFrequentCustomers,
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isTonCuoc
                  ? 'Đã đồng bộ file Tồn cước '
                        '(${importResult.processedCount} thuê bao còn tồn)!'
                  : 'Đã nạp Đầu kỳ & lưu Sổ tay '
                        '(${importResult.processedCount} thuê bao)!',
            ),
          ),
        );
      }
    }
  }

  Future<void> _exportNotebookBackup() async {
    try {
      final database = await DbHelper.db;
      final customers = await database.query(
        'so_tay_khach_hang',
        columns: [
          'ma_tb',
          'khu_vuc',
          'hinh_thuc',
          'ghi_chu',
          'latitude',
          'longitude',
        ],
        where: 'user_id = ?',
        whereArgs: [DbHelper.currentUserId],
        orderBy: 'ma_tb ASC',
      );
      final backup = DbHelper.encodeNotebookBackup(customers);
      final directory = await getTemporaryDirectory();
      final file = File(
        p.join(
          directory.path,
          'So_Tay_Khach_Hang_${DateTime.now().microsecondsSinceEpoch}.json',
        ),
      );
      await file.writeAsString(backup, encoding: utf8, flush: true);
      await AuthLicenseService.instance.uploadNotebookBackup(
        DbHelper.currentUserId,
        backup,
      );
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          text: 'Bản sao lưu Sổ tay khách hàng',
        ),
      );
      _showMessage('Đã tạo bản sao lưu gồm ${customers.length} khách hàng.');
    } on Exception catch (error) {
      _showMessage('Không thể sao lưu Sổ tay: $error');
    }
  }

  Future<void> _restoreNotebookBackup() async {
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
      if (customers.isEmpty) {
        _showMessage('File sao lưu không có dữ liệu khách hàng.');
        return;
      }

      final shouldRestore = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Khôi phục Sổ tay?'),
          content: Text(
            'Sẽ khôi phục ${customers.length} khách hàng. Hình thức, ghi chú '
            'và tọa độ GPS cùng mã thuê bao sẽ được cập nhật; thông tin tên, '
            'địa chỉ và trạng thái thu hiện có trên máy được giữ nguyên.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Khôi phục'),
            ),
          ],
        ),
      );
      if (shouldRestore != true || !mounted) return;

      final database = await DbHelper.db;
      await database.transaction((transaction) async {
        final batch = transaction.batch();
        for (final customer in customers) {
          final maTb = customer['ma_tb'] as String;
          batch.insert('so_tay_khach_hang', {
            'user_id': DbHelper.currentUserId,
            'ma_tb': maTb,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          batch.update(
            'so_tay_khach_hang',
            {
              if ((customer['khu_vuc'] as String).isNotEmpty)
                'khu_vuc': customer['khu_vuc'],
              'hinh_thuc': customer['hinh_thuc'],
              'ghi_chu': customer['ghi_chu'],
              'latitude': customer['latitude'],
              'longitude': customer['longitude'],
              'co_thay_doi': 1,
            },
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [DbHelper.currentUserId, maTb],
          );
          batch.update(
            'khach_hang',
            {
              'hinh_thuc': customer['hinh_thuc'],
              'ghi_chu': customer['ghi_chu'],
              'co_thay_doi': 1,
            },
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [DbHelper.currentUserId, maTb],
          );
        }
        await batch.commit(noResult: true);
      });
      await CloudSyncService.instance.markLocalChanged();
      await _loadData();
      _showMessage('Đã khôi phục ${customers.length} khách hàng vào Sổ tay.');
    } on FormatException catch (error) {
      _showMessage('File sao lưu không hợp lệ: ${error.message}');
    } on Exception catch (error) {
      _showMessage('Không thể khôi phục Sổ tay: $error');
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
    final dir = await getTemporaryDirectory();
    final path = p.join(dir.path, 'Ket_Qua_Thu_Cuoc.csv');
    final file = File(path);
    await file.writeAsString('\uFEFF$csvData', encoding: utf8);
    await SharePlus.instance.share(
      ShareParams(files: [XFile(path)], text: 'Báo cáo kết quả thu cước'),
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
                        onSelected: (_) =>
                            setSheetState(() => selectedMethod = method),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                FilterChip(
                  label: const Text('Sắp chặn'),
                  selected: onlyUrgentBlock,
                  onSelected: (value) =>
                      setSheetState(() => onlyUrgentBlock = value),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => setSheetState(() {
                        selectedArea = 'Tất cả';
                        selectedMethod = 'Tất cả';
                        onlyUrgentBlock = false;
                      }),
                      child: const Text('Xóa lọc'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () {
                        _applyFilters(() {
                          _selectedArea = selectedArea;
                          _selectedMethod = selectedMethod;
                          _onlyUrgentBlock = onlyUrgentBlock;
                        });
                        Navigator.of(sheetContext).pop();
                      },
                      child: const Text('Áp dụng'),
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

  void _setNearbyRadius(double? meters) {
    setState(() {
      _radiusMeters = meters;
      _filteredData = _filterData(_allData);
    });
  }

  AppBar _buildAppBar() {
    return AppBar(
      title: const Text('Thu Cước'),
      actions: [
        Stack(
          alignment: Alignment.center,
          children: [
            IconButton(
              tooltip: 'Đồng bộ Sổ tay với mây',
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
        PopupMenuButton<String>(
          tooltip: 'Thao tác khác',
          onSelected: _handleMenuSelection,
          itemBuilder: (context) => [
            const PopupMenuItem(
              value: 'quick_tag',
              child: Text('Gắn nhanh hình thức'),
            ),
            const PopupMenuItem(
              value: 'import',
              child: Text('Nhập file Đầu kỳ'),
            ),
            const PopupMenuItem(value: 'export', child: Text('Xuất báo cáo')),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'nearby',
              enabled: !_isLocating,
              child: Text(
                _isLocating
                    ? 'Đang định vị...'
                    : _nearbyMode
                    ? 'Tắt tìm nhà quanh đây'
                    : 'Tìm nhà quanh đây',
              ),
            ),
            if (_nearbyMode) ...[
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'radius_200',
                child: Text('Bán kính: 200 m'),
              ),
              const PopupMenuItem(
                value: 'radius_500',
                child: Text('Bán kính: 500 m'),
              ),
              const PopupMenuItem(
                value: 'radius_1000',
                child: Text('Bán kính: 1 km'),
              ),
              const PopupMenuItem(
                value: 'radius_all',
                child: Text('Tất cả nhà có GPS'),
              ),
            ],
            PopupMenuItem(
              value: 'today',
              child: Text(
                _selectedStatus == 99
                    ? 'Tắt danh sách tác động hôm nay'
                    : 'Xem tác động hôm nay ($_todayActivityCount)',
              ),
            ),
            const PopupMenuDivider(),
            const PopupMenuItem(
              value: 'renew',
              child: Text('Gia hạn bản quyền'),
            ),
            const PopupMenuItem(value: 'backup', child: Text('Sao lưu Sổ tay')),
            const PopupMenuItem(
              value: 'restore',
              child: Text('Khôi phục Sổ tay'),
            ),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'sign_out', child: Text('Đăng xuất')),
          ],
        ),
      ],
    );
  }

  Widget _buildSummaryCard() {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          _summaryItem(
            'Tiền mặt cầm',
            currencyFmt.format(_cashTotal),
            AppColors.success,
          ),
          Container(width: 1, height: 32, color: AppColors.border),
          _summaryItem(
            'Đã gạch nợ',
            currencyFmt.format(_debtTotal),
            Colors.blue.shade600,
          ),
          Container(width: 1, height: 32, color: AppColors.border),
          _summaryItem(
            'Gạch chưa thu',
            currencyFmt.format(_writtenOffTotal),
            AppColors.warning,
          ),
        ],
      ),
    );
  }

  Widget _summaryItem(String label, String value, Color color) {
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
          Text(
            value,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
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
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              decoration: InputDecoration(
                hintText: 'Tìm tên, mã account, SĐT, ghi chú...',
                fillColor: Colors.white,
                prefixIcon: const Icon(
                  Icons.search,
                  color: AppColors.textSecondary,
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
            borderRadius: BorderRadius.circular(14),
            child: Container(
              height: 50,
              width: 50,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  const Icon(Icons.tune_rounded, color: AppColors.textPrimary),
                  if (hasActiveFilters)
                    Positioned(
                      right: 9,
                      top: 9,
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

  @override
  Widget build(BuildContext context) {
    final soDaThuTienMat = _cashCustomerCount;
    final soTacDongHomNay = _todayActivityCount;

    return Scaffold(
      appBar: _buildAppBar(),
      body: Column(
        children: [
          _buildSummaryCard(),
          _buildSearchAndFilter(),

          // 4. BỘ LỌC TRẠNG THÁI THU (CÓ TAB TÁC ĐỘNG HÔM NAY)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            child: Row(
              children: [
                _buildStatusFilterChip(
                  99,
                  'Hôm nay ($soTacDongHomNay)',
                  highlightColor: Colors.amber.shade200,
                ),
                _buildStatusFilterChip(-1, 'Tất cả (${_allData.length})'),
                _buildStatusFilterChip(0, 'Chưa thu'),
                _buildStatusFilterChip(1, 'Đã thu TM ($soDaThuTienMat)'),
                _buildStatusFilterChip(2, 'Đã gạch nợ cước'),
                _buildStatusFilterChip(3, 'Đã gạch chưa thu'),
                _buildStatusFilterChip(4, 'Hẹn lại'),
              ],
            ),
          ),
          const Divider(height: 4),

          // 5. DANH SÁCH THẺ KHÁCH HÀNG
          Expanded(
            child: _filteredData.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        _allData.isEmpty
                            ? 'Chưa có dữ liệu.\nBấm biểu tượng tải lên ở góc phải để nạp thẳng file Excel (.xlsx) hoặc CSV.'
                            : 'Không có thuê bao nào khớp bộ lọc hiện tại.\n(Đang lọc: Hình thức = "$_selectedMethod").\nBấm chọn "Tất cả" nếu muốn xem toàn bộ thuê bao.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.builder(
                    itemCount: _filteredData.length,
                    addAutomaticKeepAlives: false,
                    itemBuilder: (context, index) {
                      final customer = _filteredData[index];
                      final distance = customer['_distanceMeters'] as double?;
                      final account = customer['ma_tb'].toString();
                      return CustomerCard(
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
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusFilterChip(
    int statusVal,
    String label, {
    Color? highlightColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selectedColor: highlightColor,
        selected: _selectedStatus == statusVal,
        onSelected: (_) => _applyFilters(() {
          if (_nearbyMode && statusVal != 0) {
            _nearbyMode = false;
            _myPos = null;
          }
          _selectedStatus = statusVal;
        }),
      ),
    );
  }
}

enum _CloudSyncAction { upload, download }

class _CloudSyncRequest {
  const _CloudSyncRequest({required this.action, required this.merge});

  final _CloudSyncAction action;
  final bool merge;
}

class _CloudSyncDialog extends StatefulWidget {
  const _CloudSyncDialog({required this.snapshot});

  final CloudSyncSnapshot snapshot;

  @override
  State<_CloudSyncDialog> createState() => _CloudSyncDialogState();
}

class _CloudSyncDialogState extends State<_CloudSyncDialog> {
  bool _merge = true;

  String _formatDateTime(DateTime? value) {
    if (value == null) return 'Chưa ghi nhận';
    return DateFormat('dd/MM/yyyy HH:mm').format(value);
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    return AlertDialog(
      title: const Text('So sánh dữ liệu đồng bộ'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Máy: ${snapshot.localCustomerCount} khách\n'
              'Cập nhật: ${_formatDateTime(snapshot.localUpdatedAt)}',
            ),
            const SizedBox(height: 12),
            Text(
              'Mây: ${snapshot.cloudCustomerCount} khách\n'
              'Cập nhật: ${_formatDateTime(snapshot.cloudUpdatedAt)}',
            ),
            if (snapshot.hasPendingChanges) ...[
              const SizedBox(height: 8),
              const Text(
                'Máy có thay đổi chưa đẩy lên mây.',
                style: TextStyle(
                  color: Colors.red,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const Divider(height: 24),
            const Text(
              'Khi tải về:',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Gộp (Merge)'),
                  selected: _merge,
                  onSelected: (_) => setState(() => _merge = true),
                ),
                ChoiceChip(
                  label: const Text('Thay thế Sổ tay'),
                  selected: !_merge,
                  onSelected: (_) => setState(() => _merge = false),
                ),
              ],
            ),
            Text(
              _merge
                  ? 'Chỉ thêm/cập nhật mã có trên mây; giữ nguyên khách khác.'
                  : 'Xóa các mục Sổ tay không có trên mây trước khi tải.',
            ),
            if (snapshot.localCustomerCount == 0)
              const Text(
                'Không thể đẩy lên mây vì máy chưa có khách hàng.',
                style: TextStyle(color: Colors.red),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Hủy'),
        ),
        OutlinedButton(
          onPressed: snapshot.localCustomerCount == 0
              ? null
              : () => Navigator.pop(
                  context,
                  _CloudSyncRequest(
                    action: _CloudSyncAction.upload,
                    merge: true,
                  ),
                ),
          child: const Text('Đẩy lên mây'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            _CloudSyncRequest(action: _CloudSyncAction.download, merge: _merge),
          ),
          child: const Text('Tải về'),
        ),
      ],
    );
  }
}
