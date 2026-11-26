// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:app_thu_cuoc/main.dart';

void main() {
  testWidgets('thu cuoc screen renders', (WidgetTester tester) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    await tester.pumpWidget(const ThuCuocApp());
    await tester.pumpAndSettle();

    expect(find.text('Thu Cước (0/0)'), findsOneWidget);
    expect(find.text('Tiền mặt cầm'), findsOneWidget);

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

    final backup = DbHelper.encodeNotebookBackup([
      {
        'ma_tb': 'GPS-0',
        'hinh_thuc': 'TT',
        'ghi_chu': 'Ngõ nhỏ',
        'latitude': 0.0,
        'longitude': 0,
      },
    ]);
    final restored = DbHelper.parseNotebookBackup(backup);
    expect(restored.single['ma_tb'], 'GPS-0');
    expect(restored.single['hinh_thuc'], 'TT');
    expect(restored.single['ghi_chu'], 'Ngõ nhỏ');
    expect(restored.single['latitude'], 0.0);
    expect(restored.single['longitude'], 0.0);
    expect(
      () => DbHelper.parseNotebookBackup('{"format":"unknown"}'),
      throwsFormatException,
    );
  });
}
