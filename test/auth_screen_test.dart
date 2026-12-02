import 'package:app_thu_cuoc/screens/auth_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('offers Google sign-in without email and password forms', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));

    expect(find.text('Tiếp tục với tài khoản Google'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Quên mật khẩu?'), findsNothing);
    expect(find.text('Tạo tài khoản'), findsNothing);
  });
}
