import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/ui/onboarding/runtime_setup_page.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../plugins/support/notice_on_top.dart';
import '../shell/golden_harness.dart';

class _Logs extends LocalRuntimeLogsController {
  @override
  List<String> build() => const ['[installer] unpacking rootfs', '[installer] ready'];
}

void main() {
  testWidgets('the runtime log sheet shows its copy notice above the sheet', (tester) async {
    usePhoneSurface(tester);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => showRuntimeLogSheet(context), child: const Text('open')),
          ),
        ),
        brightness: Brightness.light,
        overrides: [localRuntimeLogsProvider.overrideWith(_Logs.new)],
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.copy));
    await tester.pumpAndSettle();

    expect(copied, '[installer] unpacking rootfs\n[installer] ready');
    const notice = '已复制 2 行';
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.descendant(of: find.byType(BottomSheet), matching: find.byType(SnackBar)), findsOneWidget);
    expect(snackBarOnTop(tester, notice), isTrue);

    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
}
