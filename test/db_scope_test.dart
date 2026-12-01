import 'dart:io';

import 'package:app_thu_cuoc/services/db_helper.dart';
import 'package:app_thu_cuoc/services/task_notes_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test(
    'migrates v4 data and keeps imports scoped to the signed-in user',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final directory = await Directory.systemTemp.createTemp('thu_cuoc_db_');
      await databaseFactory.setDatabasesPath(directory.path);

      Database? database;
      try {
        final legacyDatabase = await databaseFactory.openDatabase(
          p.join(directory.path, 'thu_cuoc_lang_co.db'),
          options: OpenDatabaseOptions(
            version: 4,
            onCreate: (db, version) async {
              await db.execute('''
              CREATE TABLE so_tay_khach_hang (
                ma_tb TEXT PRIMARY KEY, ho_ten TEXT, dia_chi TEXT, sdt TEXT,
                dich_vu TEXT, to_thu_goc TEXT, khu_vuc TEXT, hinh_thuc TEXT,
                ghi_chu TEXT, latitude REAL, longitude REAL
              )
            ''');
              await db.execute('''
              CREATE TABLE khach_hang (
                ma_tb TEXT PRIMARY KEY, ho_ten TEXT, dia_chi TEXT, sdt TEXT,
                dich_vu TEXT, to_thu_goc TEXT, khu_vuc TEXT, hinh_thuc TEXT,
                ghi_chu TEXT, dau_ky INTEGER DEFAULT 0, ton_cuoc INTEGER DEFAULT 0,
                du_kien_chan TEXT, trang_thai_tb TEXT, trang_thai INTEGER DEFAULT 0,
                ngay_cap_nhat TEXT, gio_cap_nhat TEXT,
                con_ton_cuoc INTEGER DEFAULT 1
              )
            ''');
            },
          ),
        );
        await legacyDatabase.insert('so_tay_khach_hang', {
          'ma_tb': 'OLD-NOTE',
          'khu_vuc': 'Thôn Cũ',
        });
        await legacyDatabase.insert('khach_hang', {
          'ma_tb': 'OLD-CUSTOMER',
          'trang_thai': 0,
          'con_ton_cuoc': 1,
        });
        await legacyDatabase.close();

        database = await DbHelper.db;
        final migrated = await database.query(
          'khach_hang',
          where: 'ma_tb = ?',
          whereArgs: ['OLD-CUSTOMER'],
        );
        expect(migrated.single['user_id'], '__legacy__');

        final columns = await database.rawQuery(
          'PRAGMA table_info(khach_hang)',
        );
        expect(
          columns
              .where((column) => column['pk'] != 0)
              .map((column) => column['name'])
              .toList(),
          ['user_id', 'ma_tb'],
        );
        expect(
          columns.any((column) => column['name'] == 'co_thay_doi'),
          isTrue,
        );
        expect(columns.any((column) => column['name'] == 'updated_at'), isTrue);
        expect(
          columns.any((column) => column['name'] == 'billing_cycle'),
          isTrue,
        );
        final indexes = await database.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index'",
        );
        expect(
          indexes.map((index) => index['name']),
          containsAll([
            'idx_kh_filter',
            'idx_kh_khuvuc',
            'idx_gia_han_user_expire',
          ]),
        );

        DbHelper.setCurrentUserId('alice');
        await DbHelper.claimLegacyData('alice');
        await DbHelper.saveRenewal(
          account: 'RENEW-ALICE',
          name: 'Khách Alice',
          renewalDate: DateTime(2026, 1, 31),
          months: 1,
        );
        final aliceRenewals = await DbHelper.getRenewals();
        expect(aliceRenewals.single['ngay_het_han'], '2026-02-28');
        DbHelper.setCurrentUserId('bob');
        expect(await DbHelper.getRenewals(), isEmpty);
        DbHelper.setCurrentUserId('alice');
        final claimedNotes = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OLD-NOTE'],
        );
        expect(claimedNotes.single['khu_vuc'], 'Thôn Cũ');

        final taskNotes = TaskNotesService.instance;
        final taskGroup = await taskNotes.ensureDefaultGroup();
        await taskNotes.saveTask(
          groupId: taskGroup['id'] as String,
          title: 'Gọi khách hẹn gia hạn',
          details: 'Sau 14 giờ',
          dueDate: '2027-01-02',
          dueTime: '14:30',
          linkedAccount: 'OLD-CUSTOMER',
          syncGoogle: true,
        );
        final localTasks = await taskNotes.getTasks();
        expect(localTasks.single['tieu_de'], 'Gọi khách hẹn gia hạn');
        expect(localTasks.single['sync_status'], 1);
        final taskSnapshot = await DbHelper.readLocalSnapshot();
        expect(taskSnapshot['version'], 5);
        expect(
          (taskSnapshot['ghi_chu'] as List<Map<String, dynamic>>).single['id'],
          localTasks.single['id'],
        );
        DbHelper.setCurrentUserId('bob');
        expect(await taskNotes.getTasks(), isEmpty);
        DbHelper.setCurrentUserId('alice');

        final cloudTaskSnapshot = {
          ...taskSnapshot,
          'ghi_chu': [
            {
              ...(taskSnapshot['ghi_chu'] as List<Map<String, dynamic>>).single,
              'tieu_de': 'Phiên bản cloud cũ hơn',
              'sync_status': 0,
              'updated_at': '2099-01-01T00:00:00.000Z',
            },
          ],
        };
        final mergedTaskSnapshot = DbHelper.mergeSnapshots(
          taskSnapshot,
          cloudTaskSnapshot,
        ).mergedData;
        expect(
          (mergedTaskSnapshot['ghi_chu'] as List<Map<String, dynamic>>)
              .single['tieu_de'],
          'Gọi khách hẹn gia hạn',
        );

        await DbHelper.assignQuickMethod(account: 'OLD-CUSTOMER', method: 'TT');
        final assignedCustomer = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OLD-CUSTOMER'],
        );
        final assignedNotebook = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OLD-CUSTOMER'],
        );
        expect(assignedCustomer.single['hinh_thuc'], 'TT');
        expect(assignedCustomer.single['co_thay_doi'], 1);
        expect(assignedCustomer.single['updated_at'], isNull);
        expect(assignedNotebook.single['hinh_thuc'], 'TT');
        expect(assignedNotebook.single['co_thay_doi'], 1);
        expect(assignedNotebook.single['updated_at'], isNotNull);

        await database.insert('so_tay_khach_hang', {
          'user_id': 'alice',
          'ma_tb': 'OTHER-VILLAGE',
          'khu_vuc': 'Thôn Khác',
          'hinh_thuc': 'HD',
        });
        final cloudSnapshot = {
          'format': 'app_thu_cuoc_notebook_backup',
          'version': 3,
          'so_tay': [
            {
              'ma_tb': 'OLD-CUSTOMER',
              'khu_vuc': 'Thôn Đồng Bộ',
              'hinh_thuc': 'CK',
              'ghi_chu': 'Ghi chú cloud',
              'lat': 16.4,
              'lng': 107.6,
              'updated_at': '2099-01-01T00:00:00.000',
            },
            {'ma_tb': 'CLOUD-ONLY', 'khu_vuc': 'Thôn Mới', 'hinh_thuc': 'TT'},
          ],
          'ky_cuoc': <Map<String, dynamic>>[],
        };
        final preview = DbHelper.mergeSnapshots(
          await DbHelper.readLocalSnapshot(),
          cloudSnapshot,
        );
        await DbHelper.applySnapshot(preview.mergedData, replace: true);
        final mergedExisting = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OLD-CUSTOMER'],
        );
        final retainedVillage = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OTHER-VILLAGE'],
        );
        final addedCloudCustomer = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'CLOUD-ONLY'],
        );
        expect(mergedExisting.single['khu_vuc'], 'Thôn Đồng Bộ');
        expect(mergedExisting.single['hinh_thuc'], 'CK');
        expect(retainedVillage.single['khu_vuc'], 'Thôn Khác');
        expect(addedCloudCustomer.single['hinh_thuc'], 'TT');
        expect(addedCloudCustomer.single['co_thay_doi'], 0);

        await DbHelper.importRowsList([
          [
            ['Số thuê bao', 'Họ và tên', 'Tổ thu'],
            ['AREA-SHORT', 'Khách ngắn', 'An Cư Tân'],
            [
              'AREA-LONG',
              'Khách dài',
              'An Cư Tân Lăng Cô Phú Lộc Thừa Thiên Huế',
            ],
            ['AREA-1', 'Khách 1', 'Thôn 1 Lộc Điền Phú Lộc'],
            ['AREA-2', 'Khách 2', 'Thôn 2 Lộc Điền Phú Lộc'],
            ['AREA-3', 'Khách 3', 'Thôn 3 Lộc Điền Phú Lộc'],
          ],
        ], isTonCuocFile: false);
        final importedAreas = await database.query(
          'khach_hang',
          columns: ['ma_tb', 'khu_vuc', 'billing_cycle'],
          where: 'user_id = ? AND ma_tb LIKE ?',
          whereArgs: ['alice', 'AREA-%'],
        );
        final areasByAccount = {
          for (final row in importedAreas) row['ma_tb']: row['khu_vuc'],
        };
        expect(areasByAccount['AREA-SHORT'], 'An Cư Tân');
        expect(areasByAccount['AREA-LONG'], 'An Cư Tân');
        expect(areasByAccount['AREA-1'], 'Thôn 1');
        expect(areasByAccount['AREA-2'], 'Thôn 2');
        expect(areasByAccount['AREA-3'], 'Thôn 3');
        expect(
          importedAreas.every(
            (row) => RegExp(
              r'^\d{4}-(0[1-9]|1[0-2])$',
            ).hasMatch(row['billing_cycle'] as String),
          ),
          isTrue,
        );

        for (final customer in [
          {'ma_tb': 'PAID', 'trang_thai': 1, 'con_ton_cuoc': 0},
          {'ma_tb': 'GRADED', 'trang_thai': 3, 'con_ton_cuoc': 0},
          {'ma_tb': 'MISSING', 'trang_thai': 0, 'con_ton_cuoc': 1},
          {'ma_tb': 'WRITTEN_OFF', 'trang_thai': 2, 'con_ton_cuoc': 1},
        ]) {
          await database.insert('khach_hang', {
            'user_id': 'alice',
            ...customer,
          });
        }
        await database.insert('khach_hang', {
          'user_id': 'bob',
          'ma_tb': 'BOB-ONLY',
          'trang_thai': 0,
          'con_ton_cuoc': 1,
        });
        final localSnapshot = await DbHelper.readLocalSnapshot();
        final pendingAccounts =
            (localSnapshot['ky_cuoc'] as List<Map<String, dynamic>>)
                .map((row) => row['ma_tb'])
                .toSet();
        expect(pendingAccounts, containsAll(['PAID', 'GRADED', 'WRITTEN_OFF']));
        await DbHelper.saveLocalSnapshotBackup(localSnapshot);
        final safetyBackup = await DbHelper.readLocalSnapshotBackup();
        expect(
          (safetyBackup!['ky_cuoc'] as List<Map<String, dynamic>>).map(
            (row) => row['ma_tb'],
          ),
          contains('GRADED'),
        );

        await DbHelper.importRowsList([
          [
            ['Số thuê bao', 'Tổ thu'],
            ['INCLUDED', 'Thôn Mới - Xã Phú Hải'],
          ],
        ], isTonCuocFile: true);

        final aliceRows = await database.query(
          'khach_hang',
          where: 'user_id = ?',
          whereArgs: ['alice'],
        );
        final rowsByAccount = {for (final row in aliceRows) row['ma_tb']: row};
        expect(rowsByAccount.containsKey('PAID'), isTrue);
        expect(rowsByAccount.containsKey('GRADED'), isTrue);
        expect(rowsByAccount['MISSING']?['con_ton_cuoc'], 0);
        expect(rowsByAccount['WRITTEN_OFF']?['con_ton_cuoc'], 0);
        expect(rowsByAccount['INCLUDED']?['khu_vuc'], 'Thôn Mới');
        expect(
          await database.query(
            'khach_hang',
            where: 'user_id = ? AND ma_tb = ?',
            whereArgs: ['bob', 'BOB-ONLY'],
          ),
          hasLength(1),
        );

        await DbHelper.importRowsList([
          [
            [
              'MÃ ACCOUNT',
              'HỌ VÀ TÊN',
              'ĐỊA CHỈ',
              'SĐT',
              'DỊCH VỤ',
              'TỒN CƯỚC',
              'DỰ KIẾN CHẶN',
              'TỔ THU',
            ],
            [
              'CONTACT-1',
              'Khách Cloud',
              'Thôn Đông',
              '0912345678',
              'Di động',
              '185000',
              '30/11/2026',
              'Thôn Đông',
            ],
          ],
        ], isTonCuocFile: false);
        await DbHelper.importRowsList([
          [
            ['Mã Account'],
            ['CONTACT-1'],
          ],
        ], isTonCuocFile: false);

        final customerBeforeBackup = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'CONTACT-1'],
        );
        expect(customerBeforeBackup.single['ho_ten'], 'Khách Cloud');
        expect(customerBeforeBackup.single['sdt'], '0912345678');
        expect(customerBeforeBackup.single['ton_cuoc'], 185000);
        expect(customerBeforeBackup.single['du_kien_chan'], '30/11/2026');

        final contactSnapshot = await DbHelper.readLocalSnapshot();
        final encodedContact = DbHelper.encodeNotebookBackup(
          contactSnapshot['so_tay'] as List<Map<String, dynamic>>,
          kyCuoc: contactSnapshot['ky_cuoc'] as List<Map<String, dynamic>>,
          giaHan: contactSnapshot['gia_han'] as List<Map<String, dynamic>>,
          nhomGhiChu:
              contactSnapshot['nhom_ghi_chu'] as List<Map<String, dynamic>>,
          ghiChu: contactSnapshot['ghi_chu'] as List<Map<String, dynamic>>,
        );
        await DbHelper.applySnapshot(
          DbHelper.parseNotebookBackup(encodedContact),
          replace: true,
        );
        final customerAfterRestore = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'CONTACT-1'],
        );
        expect(customerAfterRestore.single['ho_ten'], 'Khách Cloud');
        expect(customerAfterRestore.single['sdt'], '0912345678');
        expect(customerAfterRestore.single['ton_cuoc'], 185000);
        expect(await DbHelper.getRenewals(), hasLength(1));
        expect(await taskNotes.getTasks(), hasLength(1));

        await DbHelper.deleteRenewal(aliceRenewals.single['id'] as String);
        expect(await DbHelper.getRenewals(), isEmpty);
        final deletedRenewals = await DbHelper.readLocalSnapshot();
        expect(
          (deletedRenewals['gia_han'] as List<Map<String, dynamic>>)
              .single['is_deleted'],
          1,
        );

        expect(DbHelper.cleanAmount('500'), 500);
        expect(DbHelper.cleanAmount('500.00'), 500);
        expect(DbHelper.cleanAmount('1.200'), 1200);
        expect(DbHelper.cleanAmount('500', inThousands: true), 500000);

        await database.update(
          'khach_hang',
          {'con_ton_cuoc': 0},
          where: 'user_id = ?',
          whereArgs: ['alice'],
        );
        await database.insert('khach_hang', {
          'user_id': 'alice',
          'ma_tb': 'BLANK-AMOUNTS',
          'dau_ky': 42000,
          'ton_cuoc': 17000,
          'trang_thai': 0,
          'con_ton_cuoc': 1,
        });
        await database.insert('khach_hang', {
          'user_id': 'alice',
          'ma_tb': 'WILL-BE-HIDDEN',
          'dau_ky': 1000,
          'ton_cuoc': 2000,
          'trang_thai': 0,
          'con_ton_cuoc': 1,
        });
        final arrearsSheet = [
          ['Số thuê bao', 'Đầu kỳ', 'Tồn cước'],
          ['BLANK-AMOUNTS', '', ''],
          ['NEW-AMOUNTS', '500', '1.200'],
          ['ZERO-AMOUNTS', '0', '0'],
          ['NEW-BLANK-AMOUNTS', '', ''],
        ];
        final importPreview = await DbHelper.previewImportRowsList([
          arrearsSheet,
        ], isTonCuocFile: true);
        expect(importPreview.totalAccounts, 4);
        expect(importPreview.newAccounts, 3);
        expect(importPreview.hiddenAccounts, 1);

        await DbHelper.importRowsList(
          [arrearsSheet],
          isTonCuocFile: true,
          updateCurrentForAllSheets: true,
        );
        final blankAmounts = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'BLANK-AMOUNTS'],
        );
        final newAmounts = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'NEW-AMOUNTS'],
        );
        final zeroAmounts = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'ZERO-AMOUNTS'],
        );
        final newBlankAmounts = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'NEW-BLANK-AMOUNTS'],
        );
        expect(blankAmounts.single['dau_ky'], 42000);
        expect(blankAmounts.single['ton_cuoc'], 17000);
        expect(newAmounts.single['dau_ky'], 500);
        expect(newAmounts.single['ton_cuoc'], 1200);
        expect(zeroAmounts.single['dau_ky'], 0);
        expect(zeroAmounts.single['ton_cuoc'], 0);
        expect(newBlankAmounts.single['dau_ky'], 0);
        expect(newBlankAmounts.single['ton_cuoc'], 0);

        final thousandSheet = [
          ['Số thuê bao', 'Đầu kỳ', 'Tồn cước'],
          ['THOUSAND-AMOUNTS', '500', '1.2'],
        ];
        await DbHelper.importRowsList(
          [thousandSheet],
          isTonCuocFile: false,
          updateCurrentForAllSheets: true,
          amountsInThousands: true,
        );
        final thousandAmounts = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'THOUSAND-AMOUNTS'],
        );
        expect(thousandAmounts.single['dau_ky'], 500000);
        expect(thousandAmounts.single['ton_cuoc'], 12000);

        final villageSheets = [
          [
            ['Số thuê bao', 'Họ và tên', 'Tổ thu'],
            ['VILLAGE-A', 'Khách A', 'Tổ A'],
          ],
          [
            ['Số thuê bao', 'Họ và tên', 'Tổ thu'],
            ['VILLAGE-B', 'Khách B', 'Tổ B'],
          ],
        ];
        await DbHelper.importRowsList(
          villageSheets,
          isTonCuocFile: false,
          updateCurrentForAllSheets: true,
        );
        for (final account in ['VILLAGE-A', 'VILLAGE-B']) {
          expect(
            await database.query(
              'khach_hang',
              where: 'user_id = ? AND ma_tb = ?',
              whereArgs: ['alice', account],
            ),
            hasLength(1),
          );
        }

        await database.insert('khach_hang', {
          'user_id': 'alice',
          'ma_tb': 'NOTEBOOK-ONLY',
          'dau_ky': 3000,
          'ton_cuoc': 6000,
          'trang_thai': 1,
          'con_ton_cuoc': 1,
        });
        await DbHelper.importRowsList(
          [
            [
              ['Số thuê bao', 'Họ và tên', 'Hình thức', 'Ghi chú'],
              ['NOTEBOOK-ONLY', 'Tên mới', 'CK', 'Gọi buổi chiều'],
            ],
          ],
          isTonCuocFile: false,
          notebookOnly: true,
          updateCurrentForAllSheets: true,
        );
        final untouchedCurrent = await database.query(
          'khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'NOTEBOOK-ONLY'],
        );
        final learnedNotebook = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'NOTEBOOK-ONLY'],
        );
        expect(untouchedCurrent.single['ho_ten'], isNull);
        expect(untouchedCurrent.single['dau_ky'], 3000);
        expect(untouchedCurrent.single['ton_cuoc'], 6000);
        expect(untouchedCurrent.single['trang_thai'], 1);
        expect(learnedNotebook.single['ho_ten'], 'Tên mới');
        expect(learnedNotebook.single['hinh_thuc'], 'CK');
        expect(learnedNotebook.single['ghi_chu'], 'Gọi buổi chiều');

        await DbHelper.applySnapshot({
          'format': 'app_thu_cuoc_notebook_backup',
          'version': 4,
          'so_tay': <Map<String, dynamic>>[],
          'ky_cuoc': <Map<String, dynamic>>[],
          'gia_han': <Map<String, dynamic>>[],
        }, replace: true);
        final notesAfterLegacyRestore = await database.query(
          'ghi_chu',
          where: 'user_id = ?',
          whereArgs: ['alice'],
        );
        expect(notesAfterLegacyRestore, hasLength(1));

        DbHelper.setCurrentUserId('notes-only');
        await taskNotes.ensureDefaultGroup();
        expect(await DbHelper.hasLocalCustomerData('notes-only'), isTrue);
      } finally {
        await database?.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
