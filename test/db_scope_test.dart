import 'dart:io';

import 'package:app_thu_cuoc/services/db_helper.dart';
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

        DbHelper.setCurrentUserId('alice');
        await DbHelper.claimLegacyData('alice');
        final claimedNotes = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OLD-NOTE'],
        );
        expect(claimedNotes.single['khu_vuc'], 'Thôn Cũ');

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
        expect(assignedNotebook.single['hinh_thuc'], 'TT');
        expect(assignedNotebook.single['co_thay_doi'], 1);

        await database.insert('so_tay_khach_hang', {
          'user_id': 'alice',
          'ma_tb': 'OTHER-VILLAGE',
          'khu_vuc': 'Thôn Khác',
          'hinh_thuc': 'HD',
        });
        await DbHelper.applySyncedNotebookRecords([
          {
            'ma_tb': 'OLD-CUSTOMER',
            'khu_vuc': 'Thôn Đồng Bộ',
            'hinh_thuc': 'CK',
            'ghi_chu': 'Ghi chú cloud',
            'latitude': 16.4,
            'longitude': 107.6,
          },
          {'ma_tb': 'CLOUD-ONLY', 'khu_vuc': 'Thôn Mới', 'hinh_thuc': 'TT'},
        ], merge: true);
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
          columns: ['ma_tb', 'khu_vuc'],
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
        expect(rowsByAccount.containsKey('MISSING'), isFalse);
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
      } finally {
        await database?.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
