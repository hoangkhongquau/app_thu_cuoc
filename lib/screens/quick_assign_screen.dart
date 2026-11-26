import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/db_helper.dart';
import '../services/cloud_sync_service.dart';
import '../services/excel_parser.dart';

class QuickAssignScreen extends StatefulWidget {
  const QuickAssignScreen({super.key, this.onFinished});

  final VoidCallback? onFinished;

  @override
  State<QuickAssignScreen> createState() => _QuickAssignScreenState();
}

class _QuickAssignScreenState extends State<QuickAssignScreen> {
  static const methods = ['TT', 'CK', 'HD', 'IN HÓA ĐƠN', 'TTT'];

  bool _isImported = false;
  bool _isLoading = false;
  String _search = '';
  String _selectedArea = 'Tất cả';
  List<Map<String, dynamic>> _customers = [];

  Future<void> _pickAndImport() async {
    final selectedFile = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (selectedFile == null) return;
    if (!mounted) return;
    setState(() => _isLoading = true);

    try {
      final Uint8List bytes = await selectedFile.readAsBytes();
      final sheets = await ExcelParser.parseFileToSheets(
        selectedFile.name,
        bytes,
      );
      final result = await DbHelper.importRowsList(
        sheets,
        isTonCuocFile: false,
      );
      await CloudSyncService.instance.markLocalChanged();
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
      _isImported = true;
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
      if (query.isEmpty) return true;
      final text =
          '${customer['ho_ten']} ${customer['ma_tb']} ${customer['dia_chi']} ${customer['ghi_chu']}'
              .toLowerCase();
      return text.contains(query);
    }).toList();
  }

  Future<void> _assign(Map<String, dynamic> customer, String method) async {
    await DbHelper.assignQuickMethod(
      account: customer['ma_tb'].toString(),
      method: method,
    );
    await CloudSyncService.instance.markLocalChanged();
    setState(() {
      customer['hinh_thuc'] = method;
    });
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
      appBar: AppBar(
        title: const Text('Gắn nhanh hình thức'),
        backgroundColor: const Color(0xFFD32F2F),
        foregroundColor: Colors.white,
      ),
      body: !_isImported
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.upload_file,
                      size: 72,
                      color: Color(0xFFD32F2F),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Bước 1: Chọn file Đầu kỳ',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Hỗ trợ file .xlsx hoặc .csv',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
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
                          : const Icon(Icons.folder_open),
                      label: Text(
                        _isLoading ? 'Đang nạp...' : 'Chọn file Đầu kỳ',
                      ),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  color: Colors.grey.shade100,
                  child: Column(
                    children: [
                      Text(
                        'Đã gắn $_assignedCount/${_customers.length} khách',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: _customers.isEmpty
                            ? 0
                            : _assignedCount / _customers.length,
                        minHeight: 8,
                      ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: () {
                          final onFinished = widget.onFinished;
                          if (onFinished != null) {
                            onFinished();
                          } else {
                            Navigator.of(context).pop(true);
                          }
                        },
                        icon: const Icon(Icons.check_circle),
                        label: const Text('Hoàn tất & Đi thu cước'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TextField(
                    decoration: const InputDecoration(
                      hintText: 'Tìm tên, mã account, địa chỉ...',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) => setState(() => _search = value),
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      for (final area in ['Tất cả', ...areas])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(area),
                            selected: _selectedArea == area,
                            onSelected: (_) =>
                                setState(() => _selectedArea = area),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: _filteredCustomers.length,
                    itemBuilder: (context, index) {
                      final customer = _filteredCustomers[index];
                      final current = (customer['hinh_thuc'] ?? '').toString();
                      return Card(
                        margin: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (customer['ho_ten'] ?? 'Chưa có tên')
                                    .toString(),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${customer['ma_tb']} • ${customer['khu_vuc'] ?? ''}',
                                style: TextStyle(color: Colors.grey.shade700),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: methods.map((method) {
                                  final selected = current == method;
                                  return ChoiceChip(
                                    label: Text(method),
                                    selected: selected,
                                    selectedColor: const Color(0xFFFFCDD2),
                                    labelStyle: TextStyle(
                                      color: selected
                                          ? const Color(0xFFB71C1C)
                                          : null,
                                      fontWeight: selected
                                          ? FontWeight.bold
                                          : null,
                                    ),
                                    onSelected: (_) =>
                                        _assign(customer, method),
                                  );
                                }).toList(),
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
}
