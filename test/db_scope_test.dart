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

        DbHelper.setCurrentUserId('alice');
        await DbHelper.claimLegacyData('alice');
        final claimedNotes = await database.query(
          'so_tay_khach_hang',
          where: 'user_id = ? AND ma_tb = ?',
          whereArgs: ['alice', 'OLD-NOTE'],
        );
        expect(claimedNotes.single['khu_vuc'], 'Thôn Cũ');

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
