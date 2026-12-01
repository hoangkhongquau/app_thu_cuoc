import 'search_normalizer.dart';

String buildPaymentReminderMessage({
  required String account,
  required String customerName,
  required String address,
  required String service,
  required String amount,
  required String scheduledBlockDate,
}) {
  final name = _usableValue(customerName);
  final customerAddress = _usableValue(address);
  final greeting = name.isEmpty
      ? 'Kính gửi Quý khách,'
      : 'Kính gửi Anh/Chị $name,';
  final serviceLabel = _serviceLabel(service);
  final blockDate = _usableValue(scheduledBlockDate);
  final deadline = blockDate.isEmpty
      ? 'trước thời điểm bị chặn/cắt dịch vụ'
      : 'trước ngày $blockDate để tránh bị chặn/cắt dịch vụ';

  return [
    greeting,
    if (customerAddress.isNotEmpty) 'Địa chỉ: $customerAddress',
    'Quý khách vui lòng thanh toán cước $serviceLabel số tiền $amount $deadline.',
    'Mã KH: $account',
    'Xin cảm ơn!',
  ].join('\n');
}

String _serviceLabel(String service) {
  final value = _usableValue(service);
  final normalized = normalizeSearchText(value);
  if (['di dong', 'mobile', 'sim', '4g', '5g'].any(normalized.contains)) {
    return 'di động';
  }
  if (['wifi', 'wi-fi', 'internet', 'fiber', 'ftth', 'cap quang'].any(
    normalized.contains,
  )) {
    return 'Wi-Fi';
  }
  return value.isEmpty ? 'dịch vụ' : value;
}

String _usableValue(String value) {
  final normalized = value.trim();
  return normalized.isEmpty || normalized.toUpperCase() == '#N/A'
      ? ''
      : normalized;
}
