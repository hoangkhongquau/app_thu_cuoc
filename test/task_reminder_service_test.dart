import 'package:app_thu_cuoc/services/task_reminder_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

void main() {
  test('normalizes Asia/Saigon to a bundled canonical timezone', () {
    TaskReminderService.initializeTimeZoneDatabase();
    final identifier = TaskReminderService.normalizeTimeZoneId('Asia/Saigon');

    expect(identifier, 'Asia/Ho_Chi_Minh');
    expect(() => tz.getLocation(identifier), returnsNormally);
  });

  test('keeps other timezone identifiers unchanged', () {
    expect(
      TaskReminderService.normalizeTimeZoneId('America/Los_Angeles'),
      'America/Los_Angeles',
    );
  });
}
