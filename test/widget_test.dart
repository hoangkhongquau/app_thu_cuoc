import 'dart:convert';
import 'dart:typed_data';

import 'package:app_thu_cuoc/services/db_helper.dart';
import 'package:app_thu_cuoc/services/excel_parser.dart';
import 'package:app_thu_cuoc/services/search_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normalizes dynamic area names from the collection column', () {
    expect(
      DbHelper.normalizeArea('Thôn An Cư Tân - Xã Phú Hải, Huyện Phú Vang'),
      'Thôn An Cư Tân',
    );
    expect(
      DbHelper.normalizeArea('An Cư Tân, Xã Phú Hải, Tỉnh Thừa Thiên'),
      'An Cư Tân',
    );
    expect(DbHelper.normalizeArea('Phường Thuận An'), 'Khác');
  });

  test('builds area mapping from prefixes, accents, and common suffixes', () {
    final prefixMapping = DbHelper.buildAreaMapping([
      'An Cư Tân',
      'An Cư Tân Lăng Cô Phú Lộc Thừa Thiên Huế',
      'An Cu Tan Lăng Cô',
      'Loan Lý',
      'Loan Ly Lăng Cô',
    ]);
    expect(
      prefixMapping['An Cư Tân Lăng Cô Phú Lộc Thừa Thiên Huế'],
      'An Cư Tân',
    );
    expect(prefixMapping['An Cu Tan Lăng Cô'], 'An Cư Tân');
    expect(prefixMapping['Loan Ly Lăng Cô'], 'Loan Lý');

    final suffixMapping = DbHelper.buildAreaMapping([
      'Thôn 1 Lộc Điền Phú Lộc',
      'Thôn 2 Lộc Điền Phú Lộc',
      'Thôn 3 Lộc Điền Phú Lộc',
    ]);
    expect(suffixMapping.values.toSet(), {'Thôn 1', 'Thôn 2', 'Thôn 3'});
  });

  test('normalizes Vietnamese accents and whitespace for customer search', () {
    expect(
      normalizeSearchText('  ĐƯỜNG   Trần Hưng Đạo '),
      'duong tran hung dao',
    );
    expect(normalizeSearchText('Số Điện Thoại'), 'so dien thoai');
  });

  test('backup preserves area and still accepts version 1 files', () {
    final backup = DbHelper.encodeNotebookBackup([
      {
        'ma_tb': 'GPS-0',
        'khu_vuc': 'Thôn An Cư Tân',
        'hinh_thuc': 'TT',
        'ghi_chu': 'Ngõ nhỏ',
        'latitude': 0.0,
        'longitude': 0,
      },
    ]);
    final restored = DbHelper.parseNotebookBackup(backup);
    expect(restored.single['ma_tb'], 'GPS-0');
    expect(restored.single['khu_vuc'], 'Thôn An Cư Tân');
    expect(restored.single['hinh_thuc'], 'TT');
    expect(restored.single['ghi_chu'], 'Ngõ nhỏ');
    expect(restored.single['latitude'], 0.0);
    expect(restored.single['longitude'], 0.0);

    final versionOneBackup = jsonEncode({
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 1,
      'customers': [
        {'ma_tb': 'OLD-1', 'hinh_thuc': 'CK'},
      ],
    });
    expect(
      DbHelper.parseNotebookBackup(versionOneBackup).single['khu_vuc'],
      '',
    );
    expect(
      () => DbHelper.parseNotebookBackup('{"format":"unknown"}'),
      throwsFormatException,
    );
  });

  test('parses CSV data in the background', () async {
    final sheets = await ExcelParser.parseFileToSheets(
      'customers.csv',
      Uint8List.fromList(utf8.encode('Số thuê bao,Họ và tên\n001,A')),
    );
    expect(sheets, [
      [
        ['Số thuê bao', 'Họ và tên'],
        ['001', 'A'],
      ],
    ]);
  });

  test('finds missing customers with frequent payment methods', () {
    final result = DbHelper.findMissingFrequentCustomers(
      customers: [
        {'ma_tb': 'MISSING-TT', 'ho_ten': 'A', 'hinh_thuc': 'tt'},
        {'ma_tb': 'MISSING-INVOICE', 'ho_ten': 'B', 'hinh_thuc': 'IN HÓA ĐƠN'},
        {'ma_tb': 'MISSING-HD', 'ho_ten': 'C', 'hinh_thuc': 'HD'},
        {'ma_tb': 'MISSING-CK', 'ho_ten': 'D', 'hinh_thuc': 'CK'},
        {'ma_tb': 'MISSING-TTT', 'ho_ten': 'E', 'hinh_thuc': 'TTT'},
        {'ma_tb': 'PRESENT', 'ho_ten': 'F', 'hinh_thuc': 'TT'},
      ],
      importedAccounts: {'PRESENT'},
    );
    expect(result.map((customer) => customer['ma_tb']).toSet(), {
      'MISSING-TT',
      'MISSING-INVOICE',
      'MISSING-HD',
    });
  });
}
