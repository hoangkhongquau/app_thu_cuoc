import 'package:app_thu_cuoc/services/customer_sort.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final customers = [
    {'ma_tb': 'A', 'ton_cuoc': 100, 'du_kien_chan': '12/12/2026'},
    {'ma_tb': 'B', 'ton_cuoc': 300, 'du_kien_chan': ''},
    {'ma_tb': 'C', 'ton_cuoc': 200, 'du_kien_chan': '2026-12-05'},
  ];

  test('sorts amounts in both directions and keeps ties stable', () {
    expect(
      sortCustomers(customers, CustomerSortOrder.amountHighToLow)
          .map((customer) => customer['ma_tb']),
      ['B', 'C', 'A'],
    );
    expect(
      sortCustomers(customers, CustomerSortOrder.amountLowToHigh)
          .map((customer) => customer['ma_tb']),
      ['A', 'C', 'B'],
    );
  });

  test('sorts earliest block dates first and missing dates last', () {
    expect(
      sortCustomers(customers, CustomerSortOrder.blockDateEarliest)
          .map((customer) => customer['ma_tb']),
      ['C', 'A', 'B'],
    );
  });

  test('keeps the existing order by default', () {
    expect(
      sortCustomers(customers, CustomerSortOrder.defaultOrder)
          .map((customer) => customer['ma_tb']),
      ['A', 'B', 'C'],
    );
  });
}
