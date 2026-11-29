import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:syslog_scout/main.dart';

void main() {
  testWidgets('SyslogServerApp renders initial screen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(const SyslogServerApp());
    await tester.pumpAndSettle();

    expect(find.text('SYSLOG SCOUT'), findsOneWidget);
    expect(find.text('Start Server'), findsOneWidget);
    expect(find.text('Load Demo'), findsOneWidget);
    expect(find.byTooltip('User Manual (PDF)'), findsOneWidget);
  });
}
