import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/db_helper.dart';
import '../services/excel_parser.dart';
import '../theme/app_theme.dart';

class QuickAssignScreen extends StatefulWidget {
  const QuickAssignScreen({super.key, this.onFinished});

  final VoidCallback? onFinished;

  @override
  State<QuickAssignScreen> createState() => _QuickAssignScreenState();
}

class _QuickAssignScreenState extends State<QuickAssignScreen> {
  static const methods = ['TT', 'CK', 'HD', 'IN HÓA ĐƠN', 'TTT'];

  int _currentStep = 0;
  bool _isLoading = false;
  bool _onlyUntagged = false;
  String _search = '';
  String _selectedArea = 'Tất cả';
  List<Map<String, dynamic>> _customers = [];
  final Set<String> _savingAccounts = {};

  Future<void> _pickAndImport() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);

    try {
      final selectedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'csv'],
      );
      if (selectedFile == null || !mounted) return;

      final Uint8List bytes = await selectedFile.readAsBytes();
      final workbook = await ExcelParser.parseWorkbook(
        selectedFile.name,
        bytes,
      );
      if (!mounted) return;
      final sheets = workbook.map((sheet) => sheet.rows).toList();
      final validIndexes = DbHelper.findImportableSheetIndexes(sheets);
      if (validIndexes.isEmpty) {
        throw const FormatException(
          'Không tìm thấy sheet có tiêu đề Số thuê bao hoặc Mã account.',
        );
      }
      final selectedIndexes = validIndexes.length == 1
          ? validIndexes
          : await showDialog<List<int>>(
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
      if (!mounted || selectedIndexes == null || selectedIndexes.isEmpty) {
        return;
      }
      final selectedSheets = [
        for (final index in selectedIndexes) sheets[index],
      ];
      final preview = await DbHelper.previewImportRowsList(
        selectedSheets,
        isTonCuocFile: false,
      );
      if (!mounted) return;
      if (preview.totalAccounts == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sheet đã chọn không có mã thuê bao.')),
        );
        return;
      }
      var amountsInThousands = false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Xem trước danh sách đầu kỳ'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Tổng mã đọc được: ${preview.totalAccounts}'),
                  Text('Số mã mới: ${preview.newAccounts}'),
                  const Text('Số mã sẽ bị ẩn (hết tồn): 0'),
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
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Xác nhận nạp'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true) return;
      final result = await DbHelper.importRowsList(
        selectedSheets,
        isTonCuocFile: false,
        updateCurrentForAllSheets: true,
        amountsInThousands: amountsInThousands,
      );
      await _loadCustomers(result.importedAccounts);
    } on Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Không thể nạp file: $error')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadCustomers(Set<String> accounts) async {
    final database = await DbHelper.db;
    final rows = await database.query(
      'khach_hang',
      where: 'user_id = ?',
      whereArgs: [DbHelper.currentUserId],
      orderBy: 'khu_vuc ASC, ho_ten ASC',
    );
    final imported = accounts.isEmpty
        ? rows.map((row) => row['ma_tb'].toString()).toSet()
        : accounts;
    final customers = rows
        .where((row) => imported.contains(row['ma_tb'].toString()))
        .map(Map<String, dynamic>.from)
        .toList();
    if (!mounted) return;
    setState(() {
      _customers = customers;
      _currentStep = 1;
    });
  }

  int get _assignedCount => _customers
      .where((customer) => (customer['hinh_thuc'] ?? '').toString().isNotEmpty)
      .length;

  List<Map<String, dynamic>> get _filteredCustomers {
    final query = _search.trim().toLowerCase();
    return _customers.where((customer) {
      final area = (customer['khu_vuc'] ?? '').toString();
      if (_selectedArea != 'Tất cả' && area != _selectedArea) return false;
      final method = (customer['hinh_thuc'] ?? '').toString();
      if (_onlyUntagged && method.isNotEmpty) return false;
      if (query.isEmpty) return true;
      final text =
          '${customer['ho_ten']} ${customer['ma_tb']} ${customer['dia_chi']} ${customer['ghi_chu']}'
              .toLowerCase();
      return text.contains(query);
    }).toList();
  }

  Future<void> _assign(Map<String, dynamic> customer, String method) async {
    final account = customer['ma_tb'].toString();
    if (_savingAccounts.contains(account)) return;
    final previousMethod = customer['hinh_thuc'];
    setState(() {
      _savingAccounts.add(account);
      customer['hinh_thuc'] = method;
    });

    try {
      await DbHelper.assignQuickMethod(account: account, method: method);
    } on Exception catch (error) {
      if (mounted) {
        setState(() => customer['hinh_thuc'] = previousMethod);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không thể lưu hình thức thu: $error')),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _savingAccounts.remove(account));
    }
  }

  void _finish() {
    final onFinished = widget.onFinished;
    if (onFinished != null) {
      onFinished();
    } else {
      Navigator.of(context).pop(true);
    }
  }

  int _countMethod(String method) {
    return _customers
        .where((customer) => customer['hinh_thuc'] == method)
        .length;
  }

  @override
  Widget build(BuildContext context) {
    final areas =
        _customers
            .map((customer) => (customer['khu_vuc'] ?? '').toString())
            .where((area) => area.isNotEmpty)
            .toSet()
            .toList()
          ..sort();

    return Scaffold(
      appBar: AppBar(title: const Text('Gắn nhanh hình thức')),
      body: Column(
        children: [
          _buildStepperHeader(),
          Expanded(
            child: _currentStep == 0
                ? _buildStep1Upload()
                : _currentStep == 1
                ? _buildStep2Tagging(areas)
                : _buildStep3Done(),
          ),
        ],
      ),
    );
  }

  Widget _buildStepperHeader() {
    const steps = ['Chọn file', 'Gắn hình thức', 'Hoàn tất'];
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      child: Row(
        children: [
          for (var index = 0; index < steps.length; index++) ...[
            Expanded(
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 13,
                    backgroundColor: index < _currentStep
                        ? AppColors.success
                        : index == _currentStep
                        ? AppColors.primary
                        : AppColors.border,
                    child: index < _currentStep
                        ? const Icon(Icons.check, size: 15, color: Colors.white)
                        : Text(
                            '${index + 1}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: index == _currentStep
                                  ? Colors.white
                                  : AppColors.textSecondary,
                            ),
                          ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      steps[index],
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: index == _currentStep
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: index == _currentStep
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            if (index < steps.length - 1)
              const Icon(
                Icons.chevron_right,
                size: 16,
                color: AppColors.border,
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildStep1Upload() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 32,
                  horizontal: 20,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.border, width: 1.5),
                ),
                child: Column(
                  children: [
                    Container(
                      width: 68,
                      height: 68,
                      decoration: const BoxDecoration(
                        color: AppColors.primaryLight,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.upload_file_rounded,
                        size: 34,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Chọn file Đầu kỳ',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Tải lên danh sách thuê bao để gắn nhanh hình thức thu',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _fileTypeBadge('.XLSX'),
                        const SizedBox(width: 8),
                        _fileTypeBadge('.CSV'),
                      ],
                    ),
                    const SizedBox(height: 24),
                    ElevatedButton.icon(
                      onPressed: _isLoading ? null : _pickAndImport,
                      icon: _isLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.folder_open_rounded, size: 20),
                      label: Text(
                        _isLoading ? 'Đang nạp...' : 'Chọn file từ máy',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 18,
                      color: AppColors.textSecondary,
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'File cần có cột Số thuê bao hoặc Mã account. Cột Tổ thu giúp tự nhận diện khu vực.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.onFinished != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _isLoading ? null : _finish,
                  child: const Text('Bỏ qua, nạp sau'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileTypeBadge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: AppColors.textSecondary,
        ),
      ),
    );
  }

  Widget _buildStep2Tagging(List<String> areas) {
    final visibleCustomers = _filteredCustomers;
    final progress = _customers.isEmpty
        ? 0.0
        : _assignedCount / _customers.length;

    return Column(
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Đã gắn $_assignedCount / ${_customers.length}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  FilterChip(
                    label: const Text(
                      'Chỉ hiện chưa gắn',
                      style: TextStyle(fontSize: 11),
                    ),
                    selected: _onlyUntagged,
                    onSelected: (value) =>
                        setState(() => _onlyUntagged = value),
                    selectedColor: AppColors.primaryLight,
                    checkmarkColor: AppColors.primary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                color: AppColors.primary,
                backgroundColor: AppColors.bg,
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Mỗi lựa chọn được lưu ngay vào Sổ tay.',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: TextField(
            decoration: const InputDecoration(
              hintText: 'Tìm tên, mã account, địa chỉ...',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
            onChanged: (value) => setState(() => _search = value),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              for (final area in ['Tất cả', ...areas])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(area),
                    selected: _selectedArea == area,
                    onSelected: (_) => setState(() => _selectedArea = area),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: visibleCustomers.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _customers.isEmpty
                          ? 'Không tìm thấy thuê bao trong file đã chọn.'
                          : 'Không có thuê bao nào khớp bộ lọc hiện tại.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                  itemCount: visibleCustomers.length,
                  itemBuilder: (context, index) =>
                      _buildCustomerCard(visibleCustomers[index]),
                ),
        ),
        _buildFinishBar(),
      ],
    );
  }

  Widget _buildCustomerCard(Map<String, dynamic> customer) {
    final account = (customer['ma_tb'] ?? '').toString();
    final rawName = (customer['ho_ten'] ?? '').toString().trim();
    final displayName = rawName.isEmpty || rawName == '#N/A'
        ? account
        : rawName;
    final area = (customer['khu_vuc'] ?? '').toString();
    final current = (customer['hinh_thuc'] ?? '').toString();
    final isSaving = _savingAccounts.contains(account);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            displayName,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
            overflow: TextOverflow.ellipsis,
          ),
          if (displayName != account || area.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              [
                if (displayName != account && account.isNotEmpty) account,
                if (area.isNotEmpty) area,
              ].join(' • '),
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final method in methods)
                ChoiceChip(
                  label: Text(method),
                  selected: current == method,
                  selectedColor: AppColors.primary,
                  side: BorderSide(
                    color: current == method
                        ? AppColors.primary
                        : AppColors.border,
                  ),
                  labelStyle: TextStyle(
                    color: current == method
                        ? Colors.white
                        : AppColors.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                  onSelected: isSaving
                      ? null
                      : (_) => _assign(customer, method),
                ),
            ],
          ),
          if (isSaving) ...[
            const SizedBox(height: 6),
            const Text(
              'Đang lưu...',
              style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFinishBar() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: ElevatedButton(
          onPressed: _isLoading || _savingAccounts.isNotEmpty
              ? null
              : () => setState(() => _currentStep = 2),
          child: Text('Lưu & Hoàn tất ($_assignedCount/${_customers.length})'),
        ),
      ),
    );
  }

  Widget _buildStep3Done() {
    final extraMethods = methods
        .where(
          (method) =>
              !['TT', 'CK', 'HD'].contains(method) && _countMethod(method) > 0,
        )
        .map((method) => '$method: ${_countMethod(method)}')
        .join(' • ');

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(
                child: SizedBox(
                  width: 80,
                  height: 80,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color(0xFFECFDF5),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_circle_rounded,
                      size: 48,
                      color: AppColors.success,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Đã lưu hình thức thành công!',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Đã gắn $_assignedCount / ${_customers.length} thuê bao',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _statCol('TT', _countMethod('TT')),
                    _statCol('CK', _countMethod('CK')),
                    _statCol('HD', _countMethod('HD')),
                  ],
                ),
              ),
              if (extraMethods.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  extraMethods,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 28),
              ElevatedButton(
                onPressed: _finish,
                child: const Text('Về danh sách Thu cước'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statCol(String label, int count) {
    return Column(
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 4),
        Text(
          '$count',
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}
