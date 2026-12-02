import 'package:intl/intl.dart';

enum CustomerSortOrder {
  defaultOrder,
  amountHighToLow,
  amountLowToHigh,
  blockDateEarliest,
}

List<Map<String, dynamic>> sortCustomers(
  Iterable<Map<String, dynamic>> customers,
  CustomerSortOrder order,
) {
  final indexed = <({int index, Map<String, dynamic> customer})>[];
  var index = 0;
  for (final customer in customers) {
    indexed.add((index: index++, customer: customer));
  }

  indexed.sort((a, b) {
    final comparison = switch (order) {
      CustomerSortOrder.defaultOrder => 0,
      CustomerSortOrder.amountHighToLow =>
        _amount(b.customer).compareTo(_amount(a.customer)),
      CustomerSortOrder.amountLowToHigh =>
        _amount(a.customer).compareTo(_amount(b.customer)),
      CustomerSortOrder.blockDateEarliest =>
        _compareBlockDates(a.customer, b.customer),
    };
    return comparison != 0 ? comparison : a.index.compareTo(b.index);
  });

  return indexed.map((entry) => entry.customer).toList();
}

num _amount(Map<String, dynamic> customer) {
  final value = customer['ton_cuoc'];
  if (value is num) return value;
  return num.tryParse(value?.toString() ?? '') ?? 0;
}

int _compareBlockDates(
  Map<String, dynamic> first,
  Map<String, dynamic> second,
) {
  final firstDate = _blockDate(first['du_kien_chan']);
  final secondDate = _blockDate(second['du_kien_chan']);
  if (firstDate == null) return secondDate == null ? 0 : 1;
  if (secondDate == null) return -1;
  return firstDate.compareTo(secondDate);
}

DateTime? _blockDate(Object? value) {
  final text = value?.toString().trim() ?? '';
  if (text.isEmpty) return null;

  final parsed = DateTime.tryParse(text);
  if (parsed != null) return parsed;

  for (final pattern in ['d/M/yyyy', 'd-M-yyyy']) {
    try {
      return DateFormat(pattern).parseStrict(text);
    } on FormatException {
      continue;
    }
  }
  return null;
}
