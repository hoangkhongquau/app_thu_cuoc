import 'package:app_thu_cuoc/screens/quick_assign_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('shows the guided upload step and supported file types', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: QuickAssignScreen()));

    expect(find.text('Chọn file'), findsOneWidget);
    expect(find.text('Gắn hình thức'), findsOneWidget);
    expect(find.text('Hoàn tất'), findsOneWidget);
    expect(find.text('.XLSX'), findsOneWidget);
    expect(find.text('.CSV'), findsOneWidget);
    expect(find.text('Chọn file từ máy'), findsOneWidget);
  });

  testWidgets(
    'allows skipping the initial upload when onboarding callback exists',
    (tester) async {
      var skipped = false;
      await tester.pumpWidget(
        MaterialApp(home: QuickAssignScreen(onFinished: () => skipped = true)),
      );

      await tester.tap(find.text('Bỏ qua, nạp sau'));
      expect(skipped, isTrue);
    },
  );
}
