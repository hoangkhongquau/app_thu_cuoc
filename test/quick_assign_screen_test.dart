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
}
