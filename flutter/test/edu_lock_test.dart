import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/pages/edu_lock_page.dart';
import 'package:flutter_hbb/edu_lock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a wrong password keeps the lock page', (tester) async {
    final controller = EduLockController(
      isPasswordSet: true,
      verify: (password) async => false,
    );
    await tester.pumpWidget(MaterialApp(
      home: EduLockPage(controller: controller, appName: '教育多媒体'),
    ));

    await tester.enterText(find.byType(TextField), 'wrong');
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();

    expect(find.text('密码错误'), findsOneWidget);
    expect(controller.isLocked, isTrue);
  });

  testWidgets('the administrator password opens the gate', (tester) async {
    final controller = EduLockController(
      isPasswordSet: true,
      verify: (password) async => password == 's3cret',
    );
    await tester.pumpWidget(MaterialApp(
      home: EduGate(
        controller: controller,
        buildLockPage: (context, c) =>
            EduLockPage(controller: c, appName: '教育多媒体'),
        child: const Text('home'),
      ),
    ));

    expect(find.text('home'), findsNothing);
    await tester.enterText(find.byType(TextField), 's3cret');
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
    expect(controller.isLocked, isFalse);
  });
}
