import 'package:app_thu_cuoc/services/payment_reminder_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('builds a Wi-Fi reminder with address, due date, and account', () {
    final message = buildPaymentReminderMessage(
      account: 'KH-123',
      customerName: 'Nguyễn An',
      address: 'Thôn Đông, xã A',
      service: 'Internet cáp quang',
      amount: '250.000 đ',
      scheduledBlockDate: '30/11/2026',
    );

    expect(
      message,
      'Kính gửi Anh/Chị Nguyễn An,\n'
      'Địa chỉ: Thôn Đông, xã A\n'
      'Quý khách vui lòng thanh toán cước Wi-Fi số tiền 250.000 đ '
      'trước ngày 30/11/2026 để tránh bị chặn/cắt dịch vụ.\n'
      'Mã KH: KH-123\n'
      'Xin cảm ơn!',
    );
  });

  test('uses the mobile label and handles missing customer details', () {
    final message = buildPaymentReminderMessage(
      account: 'KH-456',
      customerName: '#N/A',
      address: '',
      service: 'Di động trả sau',
      amount: '90.000 đ',
      scheduledBlockDate: '',
    );

    expect(message, contains('Kính gửi Quý khách,'));
    expect(message, contains('thanh toán cước di động số tiền 90.000 đ'));
    expect(message, contains('trước thời điểm bị chặn/cắt dịch vụ'));
    expect(message, contains('Mã KH: KH-456'));
    expect(message, isNot(contains('Địa chỉ:')));
  });
}
