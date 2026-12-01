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

  test('version 5 backup round-trips and accepts older files', () {
    final backup = DbHelper.encodeNotebookBackup(
      [
        {
          'ma_tb': 'GPS-0',
          'khu_vuc': 'Thôn An Cư Tân',
          'hinh_thuc': 'TT',
          'ghi_chu': 'Ngõ nhỏ',
          'latitude': 0.0,
          'longitude': 0,
          'updated_at': '2026-11-27T12:00:00.000',
        },
      ],
      kyCuoc: [
        {
          'ma_tb': 'GPS-0',
          'ho_ten': 'Khách GPS',
          'ton_cuoc': 120000,
          'trang_thai': 3,
          'ngay_cap_nhat': '2026-11-27',
          'gio_cap_nhat': '12:00',
          'updated_at': '2026-11-27T12:01:00.000',
        },
      ],
    );
    expect(backup.contains('\n'), isFalse);
    final restored = DbHelper.parseNotebookBackup(backup);
    final restoredNotebook =
        (restored['so_tay'] as List<Map<String, dynamic>>).single;
    final restoredPayment =
        (restored['ky_cuoc'] as List<Map<String, dynamic>>).single;
    expect(restored['version'], 5);
    expect(restoredNotebook['ma_tb'], 'GPS-0');
    expect(restoredNotebook['khu_vuc'], 'Thôn An Cư Tân');
    expect(restoredNotebook['hinh_thuc'], 'TT');
    expect(restoredNotebook['ghi_chu'], 'Ngõ nhỏ');
    expect(restoredNotebook['lat'], 0.0);
    expect(restoredNotebook['lng'], 0.0);
    expect(restoredPayment['trang_thai'], 3);
    expect(restored['owner_uid'], isNull);

    final prettyBackup = DbHelper.encodeNotebookBackup(
      (restored['so_tay'] as List<Map<String, dynamic>>),
      kyCuoc: (restored['ky_cuoc'] as List<Map<String, dynamic>>),
      pretty: true,
    );
    expect(prettyBackup.contains('\n'), isTrue);

    final versionOneBackup = jsonEncode({
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 1,
      'customers': [
        {'ma_tb': 'OLD-1', 'hinh_thuc': 'CK'},
      ],
    });

    final restoredVersionOne = DbHelper.parseNotebookBackup(versionOneBackup);
    expect(
      (restoredVersionOne['so_tay'] as List<Map<String, dynamic>>)
          .single['khu_vuc'],
      '',
    );
    final versionTwoBackup = jsonEncode({
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 2,
      'customers': [
        {'ma_tb': 'OLD-2', 'khu_vuc': 'Thôn Cũ', 'hinh_thuc': 'HD'},
      ],
    });
    final restoredVersionTwo = DbHelper.parseNotebookBackup(versionTwoBackup);
    expect(
      (restoredVersionTwo['so_tay'] as List<Map<String, dynamic>>)
          .single['hinh_thuc'],
      'HD',
    );
    expect(
      () => DbHelper.parseNotebookBackup('{"format":"unknown"}'),
      throwsFormatException,
    );
  });

  test('renewal dates clamp to month end and classify whole calendar days', () {
    expect(
      DbHelper.addRenewalMonths(DateTime(2026, 1, 31), 1),
      DateTime(2026, 2, 28),
    );
    expect(
      DbHelper.addRenewalMonths(DateTime(2028, 1, 31), 1),
      DateTime(2028, 2, 29),
    );
    expect(
      DbHelper.renewalDaysLeft('2026-03-01', today: DateTime(2026, 3, 1, 23)),
      0,
    );
    expect(
      DbHelper.renewalDaysLeft('2026-02-28', today: DateTime(2026, 3, 1)),
      -1,
    );
  });

  test(
    'v5 backups carry renewal records while reading v3 remains supported',
    () {
      final backup = DbHelper.encodeNotebookBackup(
        const [],
        giaHan: [
          {
            'id': 'renewal-1',
            'ma_tb': 'ACC-1',
            'ho_ten': 'Khách gia hạn',
            'sdt': '0912345678',
            'dia_chi': 'Thôn A',
            'ngay_gia_han': '2026-01-31',
            'so_thang': 1,
            'ngay_het_han': '2026-02-28',
            'ghi_chu': '',
            'updated_at': '2026-01-31T12:00:00.000',
            'is_deleted': 0,
          },
        ],
      );
      final restored = DbHelper.parseNotebookBackup(backup);
      expect(restored['version'], 5);
      expect(
        (restored['gia_han'] as List<Map<String, dynamic>>).single['ma_tb'],
        'ACC-1',
      );

      final versionThree = DbHelper.parseNotebookBackup(
        jsonEncode({
          'format': 'app_thu_cuoc_notebook_backup',
          'version': 3,
          'so_tay': [
            {'ma_tb': 'OLD-3'},
          ],
          'ky_cuoc': <Map<String, dynamic>>[],
        }),
      );
      expect(versionThree['version'], 4);
      expect(versionThree['gia_han'], isEmpty);
    },
  );

  test(
    'smart merge keeps payment state independent from notebook timestamps',
    () {
      final local = {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'so_tay': [
          {
            'ma_tb': 'FILL-EMPTY',
            'hinh_thuc': '',
            'ghi_chu': '',
            'updated_at': '2026-11-27T12:00:00.000',
          },
          {
            'ma_tb': 'METHOD-CHANGE',
            'hinh_thuc': 'TT',
            'ghi_chu': 'Ghi chú cũ',
            'updated_at': '2026-11-27T12:00:00.000',
          },
          {'ma_tb': 'PENDING-KEEP', 'updated_at': '2026-11-27T12:00:00.000'},
          {'ma_tb': 'PENDING-CLEARED', 'updated_at': '2026-11-27T12:00:00.000'},
        ],
        'ky_cuoc': [
          {
            'ma_tb': 'PENDING-KEEP',
            'trang_thai': 1,
            'updated_at': '2026-11-27T11:00:00.000',
          },
          {
            'ma_tb': 'PENDING-CLEARED',
            'trang_thai': 3,
            'updated_at': '2026-11-27T11:00:00.000',
          },
        ],
      };
      final cloud = {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'so_tay': [
          {
            'ma_tb': 'FILL-EMPTY',
            'hinh_thuc': 'CK',
            'ghi_chu': 'Ghi chú Cloud',
            'updated_at': '2026-11-27T10:00:00.000',
          },
          {
            'ma_tb': 'METHOD-CHANGE',
            'hinh_thuc': 'HD',
            'ghi_chu': 'Ghi chú mới',
            'updated_at': '2026-11-27T13:00:00.000',
          },
          {'ma_tb': 'PENDING-CLEARED', 'updated_at': '2026-11-27T12:00:00.000'},
        ],
        'ky_cuoc': <Map<String, dynamic>>[],
      };

      final preview = DbHelper.mergeSnapshots(local, cloud);
      final rows = preview.mergedData['so_tay'] as List<Map<String, dynamic>>;
      final byAccount = {for (final row in rows) row['ma_tb']: row};
      final payments =
          preview.mergedData['ky_cuoc'] as List<Map<String, dynamic>>;

      expect(byAccount['FILL-EMPTY']?['hinh_thuc'], 'CK');
      expect(byAccount['METHOD-CHANGE']?['hinh_thuc'], 'HD');
      expect(
        preview.changedList.any((change) => change['ma_tb'] == 'METHOD-CHANGE'),
        isTrue,
      );
      expect(payments.map((row) => row['ma_tb']), contains('PENDING-KEEP'));
      final cleared = payments.singleWhere(
        (row) => row['ma_tb'] == 'PENDING-CLEARED',
      );
      expect(cleared['trang_thai'], 3);
      expect(preview.preservedPendingCount, 2);
    },
  );

  test('smart merge fills missing contact and billing details from Cloud', () {
    final preview = DbHelper.mergeSnapshots(
      {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'so_tay': [
          {
            'ma_tb': 'CONTACT-1',
            'ho_ten': '',
            'sdt': '',
            'ton_cuoc': null,
            'updated_at': '2026-11-27T13:00:00.000',
          },
        ],
        'ky_cuoc': <Map<String, dynamic>>[],
      },
      {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'so_tay': [
          {
            'ma_tb': 'CONTACT-1',
            'ho_ten': 'Khách Cloud',
            'sdt': '0912345678',
            'ton_cuoc': 185000,
            'updated_at': '2026-11-27T12:00:00.000',
          },
        ],
        'ky_cuoc': <Map<String, dynamic>>[],
      },
    );
    final customer =
        (preview.mergedData['so_tay'] as List<Map<String, dynamic>>).single;
    final payment =
        (preview.mergedData['ky_cuoc'] as List<Map<String, dynamic>>).single;

    expect(customer['ho_ten'], 'Khách Cloud');
    expect(customer['sdt'], '0912345678');
    expect(customer.containsKey('ton_cuoc'), isFalse);
    expect(payment['ton_cuoc'], 185000);
    expect(preview.addedCount, 0);
  });

  test('v5 stores static and monthly data independently', () {
    final backup = DbHelper.encodeNotebookBackup(
      [
        {
          'ma_tb': 'SPLIT-1',
          'ho_ten': 'Khách',
          'ghi_chu': 'Ghi chú',
          'updated_at': '2026-11-27T12:00:00.000',
        },
      ],
      kyCuoc: [
        {
          'ma_tb': 'SPLIT-1',
          'billing_cycle': '2026-11',
          'dau_ky': 100000,
          'ton_cuoc': 120000,
          'con_ton_cuoc': 1,
          'trang_thai': 0,
          'updated_at': '2026-11-27T11:00:00.000',
        },
      ],
      ownerUid: 'firebase-user',
      billingCycle: '2026-11',
    );
    final snapshot = DbHelper.parseNotebookBackup(backup);
    final notebook = (snapshot['so_tay'] as List<Map<String, dynamic>>).single;
    final payment = (snapshot['ky_cuoc'] as List<Map<String, dynamic>>).single;

    expect(snapshot['owner_uid'], 'firebase-user');
    expect(snapshot['billing_cycle'], '2026-11');
    expect(notebook.containsKey('dau_ky'), isFalse);
    expect(notebook.containsKey('ton_cuoc'), isFalse);
    expect(notebook['updated_at'], '2026-11-27T12:00:00.000');
    expect(payment['dau_ky'], 100000);
    expect(payment['ton_cuoc'], 120000);
    expect(payment['updated_at'], '2026-11-27T11:00:00.000');
  });

  test(
    'different billing cycles bypass smart merge and retain both choices',
    () {
      final local = {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'billing_cycle': '2026-11',
        'so_tay': [
          {'ma_tb': 'LOCAL', 'ho_ten': 'Máy'},
        ],
        'ky_cuoc': <Map<String, dynamic>>[],
        'gia_han': [
          {
            'id': 'renewal-local',
            'ma_tb': 'LOCAL',
            'ho_ten': 'Khách máy',
            'ngay_gia_han': '2026-01-01',
            'so_thang': 1,
            'ngay_het_han': '2026-02-01',
            'updated_at': '2026-01-01T00:00:00.000',
          },
        ],
      };
      final drive = {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'billing_cycle': '2026-12',
        'so_tay': [
          {'ma_tb': 'DRIVE', 'ho_ten': 'Drive'},
        ],
        'ky_cuoc': <Map<String, dynamic>>[],
        'gia_han': [
          {
            'id': 'renewal-drive',
            'ma_tb': 'DRIVE',
            'ho_ten': 'Khách Drive',
            'ngay_gia_han': '2026-01-02',
            'so_thang': 1,
            'ngay_het_han': '2026-02-02',
            'updated_at': '2026-01-02T00:00:00.000',
          },
        ],
      };

      final preview = DbHelper.mergeSnapshots(local, drive);

      expect(preview.hasBillingCycleMismatch, isTrue);
      expect(preview.localSnapshot!['billing_cycle'], '2026-11');
      expect(preview.cloudSnapshot!['billing_cycle'], '2026-12');
      expect(
        (preview.mergedData['so_tay'] as List<Map<String, dynamic>>)
            .single['ma_tb'],
        'DRIVE',
      );
      expect(
        (preview.mergedData['so_tay'] as List<Map<String, dynamic>>).map(
          (row) => row['ma_tb'],
        ),
        isNot(contains('LOCAL')),
      );
      expect(
        (preview.mergedData['gia_han'] as List<Map<String, dynamic>>).map(
          (row) => row['id'],
        ),
        containsAll(['renewal-local', 'renewal-drive']),
      );
    },
  );

  test('unknown cycle does not merge with a known cycle', () {
    final local = {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 3,
      'so_tay': [
        {'ma_tb': 'LOCAL', 'ho_ten': 'Máy'},
      ],
      'ky_cuoc': <Map<String, dynamic>>[],
    };
    final drive = {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 3,
      'billing_cycle': '2026-12',
      'so_tay': [
        {'ma_tb': 'DRIVE', 'ho_ten': 'Drive'},
      ],
      'ky_cuoc': <Map<String, dynamic>>[],
    };

    final preview = DbHelper.mergeSnapshots(local, drive);

    expect(preview.hasBillingCycleMismatch, isTrue);
    expect(preview.localSnapshot!['billing_cycle'], isNull);
    expect(preview.cloudSnapshot!['billing_cycle'], '2026-12');
  });

  test('empty snapshot does not conflict with a known billing cycle', () {
    final local = {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 3,
      'billing_cycle': '2026-12',
      'so_tay': [
        {'ma_tb': 'LOCAL'},
      ],
      'ky_cuoc': <Map<String, dynamic>>[],
    };
    final emptyDrive = {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 3,
      'so_tay': <Map<String, dynamic>>[],
      'ky_cuoc': <Map<String, dynamic>>[],
    };

    final preview = DbHelper.mergeSnapshots(local, emptyDrive);

    expect(preview.hasBillingCycleMismatch, isFalse);
    expect(preview.mergedData['billing_cycle'], '2026-12');
  });

  test('snapshots owned by different Firebase users cannot be merged', () {
    final local = {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 3,
      'owner_uid': 'firebase-user-a',
      'so_tay': <Map<String, dynamic>>[],
      'ky_cuoc': <Map<String, dynamic>>[],
    };
    final drive = {
      'format': 'app_thu_cuoc_notebook_backup',
      'version': 3,
      'owner_uid': 'firebase-user-b',
      'so_tay': <Map<String, dynamic>>[],
      'ky_cuoc': <Map<String, dynamic>>[],
    };

    expect(() => DbHelper.mergeSnapshots(local, drive), throwsStateError);
  });

  test('static notebook timestamps do not decide monthly payment merges', () {
    final preview = DbHelper.mergeSnapshots(
      {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'billing_cycle': '2026-11',
        'so_tay': [
          {
            'ma_tb': 'SPLIT-1',
            'ghi_chu': 'Ghi chú mới',
            'updated_at': '2026-11-29T12:00:00.000',
          },
        ],
        'ky_cuoc': [
          {
            'ma_tb': 'SPLIT-1',
            'billing_cycle': '2026-11',
            'ton_cuoc': 100000,
            'updated_at': '2026-11-27T12:00:00.000',
          },
        ],
      },
      {
        'format': 'app_thu_cuoc_notebook_backup',
        'version': 3,
        'billing_cycle': '2026-11',
        'so_tay': [
          {
            'ma_tb': 'SPLIT-1',
            'ghi_chu': 'Ghi chú cũ',
            'updated_at': '2026-11-26T12:00:00.000',
          },
        ],
        'ky_cuoc': [
          {
            'ma_tb': 'SPLIT-1',
            'billing_cycle': '2026-11',
            'ton_cuoc': 200000,
            'updated_at': '2026-11-28T12:00:00.000',
          },
        ],
      },
    );
    final notebook =
        (preview.mergedData['so_tay'] as List<Map<String, dynamic>>).single;
    final payment =
        (preview.mergedData['ky_cuoc'] as List<Map<String, dynamic>>).single;

    expect(notebook['ghi_chu'], 'Ghi chú mới');
    expect(payment['ton_cuoc'], 200000);
  });

  test('parses CSV data in the background', () async {
    final workbook = await ExcelParser.parseWorkbook(
      'customers.csv',
      Uint8List.fromList(utf8.encode('Số thuê bao,Họ và tên\n001,A')),
    );
    expect(workbook.single.name, 'CSV');
    expect(workbook.single.rows, [
      ['Số thuê bao', 'Họ và tên'],
      ['001', 'A'],
    ]);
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

  test('finds only workbook sheets with an account header', () {
    final indexes = DbHelper.findImportableSheetIndexes([
      [
        ['Số thuê bao', 'Họ và tên'],
        ['001', 'A'],
      ],
      [
        ['Tiêu đề tổng hợp'],
        ['không có mã'],
      ],
      [
        ['Mã account', 'Tồn cước'],
        ['002', '500'],
      ],
    ]);

    expect(indexes, [0, 2]);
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
