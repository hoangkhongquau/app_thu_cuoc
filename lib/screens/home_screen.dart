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

import '../services/db_helper.dart';
import '../services/auth_license_service.dart';
import '../services/excel_parser.dart';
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
  bool _nearbyMode = false;
  bool _isLocating = false;
  Position? _myPos;
  double? _radiusMeters = 500;
  int _statusBeforeNearby = -1;

  String _searchQuery = '';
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
          };
        })
        .toList(growable: false);
    if (!mounted) return;
    setState(() {
      _allData = data;
      _soTayCount = stCount;
      _filteredData = _filterData(data);
    });
  }

  List<Map<String, dynamic>> _filterData(Iterable<Map<String, dynamic>> data) {
    final q = _searchQuery.toLowerCase().trim();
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
        String ten = (item['ho_ten'] ?? '').toString().toLowerCase();
        String dc = (item['dia_chi'] ?? '').toString().toLowerCase();
        String ma = (item['ma_tb'] ?? '').toString().toLowerCase();
        String sdt = (item['sdt'] ?? '').toString().toLowerCase();
        String gc = (item['ghi_chu'] ?? '').toString().toLowerCase();
        if (!ten.contains(q) &&
            !dc.contains(q) &&
            !ma.contains(q) &&
            !sdt.contains(q) &&
            !gc.contains(q)) {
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
    try {
      await FirebaseAuth.instance.signOut();
    } on Exception catch (error) {
      _showMessage('Không thể đăng xuất: $error');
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

  Future<Position?> _getCurrentPosition() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      _showMessage('Định vị chỉ hỗ trợ trên Android và iPhone.');
      return null;
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showMessage('Hãy bật dịch vụ định vị trên điện thoại.');
        return null;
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
        return null;
      }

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
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _loadData();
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
    final position = await _getCurrentPosition();
    if (!mounted) return;
    setState(() => _isLocating = false);
    if (position == null) return;

    setState(() {
      _statusBeforeNearby = _selectedStatus;
      _selectedStatus = 0;
      _nearbyMode = true;
      _myPos = position;
      _filteredData = _filterData(_allData);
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

  Future<void> _updateStatus(String maTb, int newStatus) async {
    final database = await DbHelper.db;
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final timeStr = DateFormat('HH:mm').format(now);
    await database.update(
      'khach_hang',
      {
        'trang_thai': newStatus,
        'ngay_cap_nhat': newStatus == 0 ? '' : today,
        'gio_cap_nhat': newStatus == 0 ? '' : timeStr,
      },
      where: 'user_id = ? AND ma_tb = ?',
      whereArgs: [DbHelper.currentUserId, maTb],
    );
    await _loadData();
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
      {'hinh_thuc': result.method, 'ghi_chu': result.note},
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
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _loadData();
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
            },
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [DbHelper.currentUserId, maTb],
          );
          batch.update(
            'khach_hang',
            {
              'hinh_thuc': customer['hinh_thuc'],
              'ghi_chu': customer['ghi_chu'],
            },
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: [DbHelper.currentUserId, maTb],
          );
        }
        await batch.commit(noResult: true);
      });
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

  @override
  Widget build(BuildContext context) {
    int tongTienMat = 0;
    int tongDaGachNoCuoc = 0;
    int tongDaGachChuaThu = 0;
    int soDaThuTienMat = 0;
    int soTacDongHomNay = 0;
    final today = _todayStr;
    final areas =
        _allData
            .map((item) => (item['khu_vuc'] ?? '').toString().trim())
            .where((area) => area.isNotEmpty)
            .toSet()
            .toList()
          ..sort();

    for (var r in _allData) {
      int st = r['trang_thai'] ?? 0;
      int tien = r['ton_cuoc'] ?? 0;
      String ngay = (r['ngay_cap_nhat'] ?? '').toString();

      if (st == 1) {
        tongTienMat += tien;
        soDaThuTienMat++;
      } else if (st == 2) {
        tongDaGachNoCuoc += tien;
      } else if (st == 3) {
        tongDaGachChuaThu += tien;
      }
      if (st != 0 && ngay == today) {
        soTacDongHomNay++;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _selectedStatus == 99
              ? 'Tác động hôm nay ($soTacDongHomNay)'
              : 'Thu Cước (${_filteredData.length}/${_allData.length})',
          style: const TextStyle(fontSize: 18),
        ),
        backgroundColor: const Color(0xFFD32F2F),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: Icon(
              _isLocating
                  ? Icons.location_searching
                  : _nearbyMode
                  ? Icons.near_me
                  : Icons.near_me_outlined,
            ),
            tooltip: _nearbyMode
                ? 'Tắt tìm nhà quanh đây'
                : 'Định vị và tìm nhà cần thu quanh đây',
            onPressed: _isLocating ? null : _toggleNearbyMode,
          ),
          if (_nearbyMode)
            PopupMenuButton<int>(
              tooltip: 'Chọn bán kính tìm kiếm',
              initialValue: _radiusMeters?.round() ?? 0,
              onSelected: (meters) {
                setState(() {
                  _radiusMeters = meters == 0 ? null : meters.toDouble();
                  _filteredData = _filterData(_allData);
                });
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 200, child: Text('Trong 200 m')),
                PopupMenuItem(value: 500, child: Text('Trong 500 m')),
                PopupMenuItem(value: 1000, child: Text('Trong 1 km')),
                PopupMenuItem(value: 0, child: Text('Tất cả nhà có GPS')),
              ],
            ),
          PopupMenuButton<String>(
            tooltip: 'Tài khoản và Sổ tay',
            onSelected: (action) {
              if (action == 'renew') {
                _showRenewalDialog();
              } else if (action == 'quick_assign') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const QuickAssignScreen()),
                );
              } else if (action == 'backup') {
                _exportNotebookBackup();
              } else if (action == 'restore') {
                _restoreNotebookBackup();
              } else {
                _signOut();
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'quick_assign',
                child: Row(
                  children: [
                    Icon(Icons.flash_on),
                    SizedBox(width: 12),
                    Text('Gắn nhanh hình thức'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'renew',
                child: Row(
                  children: [
                    Icon(Icons.qr_code_2),
                    SizedBox(width: 12),
                    Text('Gia hạn bản quyền'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'backup',
                child: Row(
                  children: [
                    Icon(Icons.backup_outlined),
                    SizedBox(width: 12),
                    Text('Sao lưu Sổ tay'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'restore',
                child: Row(
                  children: [
                    Icon(Icons.settings_backup_restore),
                    SizedBox(width: 12),
                    Text('Khôi phục Sổ tay'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'sign_out',
                child: Row(
                  children: [
                    Icon(Icons.logout),
                    SizedBox(width: 12),
                    Text('Đăng xuất'),
                  ],
                ),
              ),
            ],
          ),
          // Nút bật nhanh danh sách các thẻ tác động trong ngày hôm nay
          IconButton(
            icon: Badge(
              isLabelVisible: soTacDongHomNay > 0,
              label: Text('$soTacDongHomNay'),
              child: Icon(
                _selectedStatus == 99 ? Icons.today : Icons.history_edu,
              ),
            ),
            tooltip: 'Xem các thuê bao tác động hôm nay',
            onPressed: () {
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
            },
          ),
          IconButton(
            icon: const Icon(Icons.upload_file),
            tooltip: 'Nạp file Excel (.xlsx) hoặc CSV',
            onPressed: _pickAndImportFile,
          ),
          IconButton(
            icon: const Icon(Icons.download),
            tooltip: 'Xuất file CSV báo cáo',
            onPressed: _exportCsv,
          ),
        ],
      ),
      body: Column(
        children: [
          // 1. BẢNG ĐỐI SOÁT TIỀN QUỸ TRONG NGÀY
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            color: Colors.grey.shade100,
            child: Row(
              children: [
                _buildSummaryBox(
                  'Tiền mặt cầm',
                  currencyFmt.format(tongTienMat),
                  Colors.green.shade700,
                ),
                const SizedBox(width: 6),
                _buildSummaryBox(
                  'Đã gạch nợ cước',
                  currencyFmt.format(tongDaGachNoCuoc),
                  Colors.blue.shade700,
                ),
                const SizedBox(width: 6),
                _buildSummaryBox(
                  'Gạch chưa thu',
                  currencyFmt.format(tongDaGachChuaThu),
                  Colors.orange.shade800,
                ),
              ],
            ),
          ),

          // 2. THANH TÌM KIẾM NHANH
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
            child: TextField(
              decoration: InputDecoration(
                hintText:
                    'Tìm tên, mã account, số nhà (389), ghi chú (a râu)...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () => _applyFilters(() => _searchQuery = ''),
                      )
                    : null,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onChanged: (val) => _applyFilters(() => _searchQuery = val),
            ),
          ),

          // 3. BỘ LỌC KHU VỰC & HÌNH THỨC
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                for (final area in ['Tất cả', ...areas])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(area, style: const TextStyle(fontSize: 12)),
                      selected: _selectedArea == area,
                      onSelected: (_) =>
                          _applyFilters(() => _selectedArea = area),
                    ),
                  ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            child: Row(
              children: [
                FilterChip(
                  label: const Text('Sắp chặn', style: TextStyle(fontSize: 12)),
                  selectedColor: Colors.red.shade100,
                  selected: _onlyUrgentBlock,
                  onSelected: (v) => _applyFilters(() => _onlyUrgentBlock = v),
                ),
                const SizedBox(width: 6),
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
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(method, style: const TextStyle(fontSize: 12)),
                      selected: _selectedMethod == method,
                      onSelected: (_) =>
                          _applyFilters(() => _selectedMethod = method),
                    ),
                  ),
              ],
            ),
          ),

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
                    itemBuilder: (ctx, idx) {
                      final item = _filteredData[idx];
                      final String maTb = (item['ma_tb'] ?? '').toString();
                      final String sdt = (item['sdt'] ?? '').toString();
                      final int st = item['trang_thai'] ?? 0;
                      final String chan = (item['du_kien_chan'] ?? '')
                          .toString();
                      final String trangThaiTb = (item['trang_thai_tb'] ?? '')
                          .toString();
                      final trangThaiTbItems = trangThaiTb
                          .split(RegExp(r'[,，]'))
                          .map((status) => status.trim())
                          .where((status) => status.isNotEmpty);
                      final String ht = (item['hinh_thuc'] ?? '').toString();
                      final String gc = (item['ghi_chu'] ?? '').toString();
                      final String ngay = (item['ngay_cap_nhat'] ?? '')
                          .toString();
                      final String gio = (item['gio_cap_nhat'] ?? '')
                          .toString();
                      final distanceMeters = item['_distanceMeters'] as double?;

                      return Card(
                        margin: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        elevation: 0,
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Text(
                                      item['ho_ten'] ?? '',
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    item['_formatted_ton_cuoc'] as String,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w900,
                                      color: Color(0xFFD32F2F),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),

                              // NÚT SAO CHÉP NHANH MÃ ACCOUNT KHÁCH HÀNG
                              Tooltip(
                                message: 'Chạm để sao chép mã Account',
                                child: InkWell(
                                  onTap: () => _copyText('Account', maTb),
                                  borderRadius: BorderRadius.circular(6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.red.shade50,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: Colors.red.shade200,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.copy,
                                          size: 15,
                                          color: Color(0xFFD32F2F),
                                        ),
                                        const SizedBox(width: 5),
                                        Expanded(
                                          child: Text(
                                            'Account: $maTb',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold,
                                              color: Color(0xFFD32F2F),
                                            ),
                                          ),
                                        ),
                                        if (ngay == today &&
                                            st != 0 &&
                                            gio.isNotEmpty)
                                          Text(
                                            'Hôm nay $gio',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.green.shade800,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),

                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  if (distanceMeters != null)
                                    _buildBadge(
                                      _formatDistance(distanceMeters),
                                      Colors.green.shade700,
                                    ),
                                  _buildBadge(
                                    item['khu_vuc'] ?? '',
                                    Colors.blueGrey,
                                  ),
                                  _buildBadge(
                                    item['dich_vu'] ?? '',
                                    Colors.indigo,
                                  ),
                                  if (ht.isNotEmpty)
                                    _buildBadge(
                                      'HT: $ht',
                                      Colors.teal.shade700,
                                    ),
                                  if (chan.isNotEmpty)
                                    _buildBadge(
                                      'Chặn ngày $chan',
                                      Colors.red.shade700,
                                    ),
                                  for (final status in trangThaiTbItems)
                                    _buildBadge(
                                      status,
                                      status.toLowerCase().contains('chặn') ||
                                              status.toLowerCase().contains(
                                                'ngưng',
                                              )
                                          ? Colors.red.shade700
                                          : Colors.green.shade700,
                                    ),
                                  if (sdt.isNotEmpty)
                                    InkWell(
                                      onTap: () => _copyText('SĐT', sdt),
                                      borderRadius: BorderRadius.circular(4),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.grey.shade800
                                              .withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.copy,
                                              size: 12,
                                              color: Colors.grey.shade800,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              'SĐT: $sdt',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                                color: Colors.grey.shade800,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Đ/c: ${item['dia_chi']}',
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  color: Colors.black87,
                                ),
                              ),
                              if (gc.isNotEmpty)
                                Container(
                                  margin: const EdgeInsets.only(top: 4),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.shade100,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.sticky_note_2_outlined,
                                        size: 16,
                                        color: Colors.brown,
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          'Ghi chú: $gc',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              const SizedBox(height: 8),
                              // HÀNG NÚT BẤM TRẠNG THÁI 1 CHẠM
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  _buildActionBtn(
                                    maTb,
                                    1,
                                    st,
                                    'Tiền mặt',
                                    Colors.green,
                                  ),
                                  _buildActionBtn(
                                    maTb,
                                    2,
                                    st,
                                    'Đã gạch nợ cước',
                                    Colors.blue,
                                  ),
                                  _buildActionBtn(
                                    maTb,
                                    3,
                                    st,
                                    'Gạch chưa thu',
                                    Colors.orange.shade800,
                                  ),
                                  _buildActionBtn(
                                    maTb,
                                    4,
                                    st,
                                    'Hẹn lại',
                                    Colors.purple,
                                  ),
                                  IconButton(
                                    icon: Icon(
                                      item['latitude'] != null &&
                                              item['longitude'] != null
                                          ? Icons.location_on
                                          : Icons.location_on_outlined,
                                      color:
                                          item['latitude'] != null &&
                                              item['longitude'] != null
                                          ? Colors.green.shade700
                                          : Colors.black54,
                                    ),
                                    tooltip: 'Lưu vị trí GPS tại nhà khách',
                                    onPressed: () =>
                                        _saveCustomerLocation(item),
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.edit_note,
                                      color: Colors.black54,
                                    ),
                                    tooltip: 'Sửa Hình thức / Ghi chú',
                                    onPressed: () => _editNoteAndMethod(item),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryBox(String title, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Column(
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 11, color: Colors.black54),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBadge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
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

  Widget _buildActionBtn(
    String maTb,
    int targetStatus,
    int currentStatus,
    String label,
    Color color,
  ) {
    final bool isSelected = currentStatus == targetStatus;
    return InkWell(
      onTap: () => _updateStatus(maTb, isSelected ? 0 : targetStatus),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? color : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
            color: isSelected ? Colors.white : Colors.black87,
          ),
        ),
      ),
    );
  }
}
