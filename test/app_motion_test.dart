import 'package:app_thu_cuoc/widgets/app_motion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('TactileScale invokes its callback when tapped', (tester) async {
    var tapped = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TactileScale(
            onTap: () => tapped = true,
            child: const Text('Tap me'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Tap me'));

    expect(tapped, isTrue);
  });

  testWidgets('AnimatedMoneyText reaches the formatted total', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AnimatedMoneyText(
            value: 4200,
            formatter: _formatAmount,
            style: TextStyle(),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('4200'), findsOneWidget);
  });

  testWidgets('tab transition releases outgoing global keys', (tester) async {
    final tabKey = GlobalKey();
    var selectedTab = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: Column(
              children: [
                TextButton(
                  onPressed: () =>
                      setState(() => selectedTab = selectedTab == 0 ? 1 : 0),
                  child: const Text('Switch tab'),
                ),
                SmoothTabTransition(
                  tabKey: selectedTab,
                  child: selectedTab == 0
                      ? Container(key: tabKey, child: const Text('First tab'))
                      : const Text('Second tab'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Switch tab'));
    await tester.pump();
    await tester.tap(find.text('Switch tab'));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}

String _formatAmount(int value) => value.toString();
