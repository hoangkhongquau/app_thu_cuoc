import 'package:app_thu_cuoc/widgets/customer_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('shows the saved payment status on the customer card', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CustomerCard(
            customer: {'ma_tb': 'ACCT-02', 'trang_thai': 2},
            today: '2026-11-27',
            distanceLabel: null,
            onCopyAccount: _noop,
            onPhone: _noop,
            onStatus: _ignoreStatus,
            onSaveLocation: _noop,
            onOpenMaps: _noop,
            onEdit: _noop,
          ),
        ),
      ),
    );

    expect(find.text('Đã gạch nợ cước'), findsOneWidget);
  });

  testWidgets('falls back to account name and opens payment options', (
    tester,
  ) async {
    var copyCount = 0;
    int? updatedStatus;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomerCard(
            customer: {
              'ma_tb': 'ACCT-01',
              'ho_ten': '#N/A',
              'ton_cuoc': 120000,
              '_formatted_ton_cuoc': '120.000 đ',
            },
            today: '2026-11-27',
            distanceLabel: null,
            onCopyAccount: () => copyCount++,
            onPhone: () {},
            onStatus: (status) => updatedStatus = status,
            onSaveLocation: () {},
            onOpenMaps: () {},
            onEdit: () {},
          ),
        ),
      ),
    );

    expect(find.text('ACCT-01'), findsNWidgets(2));
    await tester.tap(find.text('ACCT-01').last);
    expect(copyCount, 1);

    await tester.tap(find.text('Thu tiền'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gạch chưa thu'));
    await tester.pumpAndSettle();

    expect(updatedStatus, 3);
  });
}

void _noop() {}

void _ignoreStatus(int status) {}
