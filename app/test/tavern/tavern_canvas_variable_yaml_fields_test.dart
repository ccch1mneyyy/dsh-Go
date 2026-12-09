import 'dart:io';
import 'dart:ui';

import 'package:dsh_app/tavern/tavern_canvas.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('message variable YAML retains ordinary own fields', () async {
    final dir = Directory.systemTemp.createTempSync('dsh-variable-yaml-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const color = Color(0xff112233);
    final page = File('${dir.path}/canvas.html')
      ..writeAsStringSync(
        tavernCanvasDocument(
          text: color,
          accent: color,
          muted: color,
          quote: color,
          emphasis: color,
          userTint: color,
          fontSize: 15,
          lineHeight: 1.6,
          nonce: 'n0nce',
        ),
      );
    final result = await Process.run(
      'node',
      ['--test', 'test/tavern/support/canvas_variable_yaml_fields_test.mjs'],
      environment: {'DSH_VARIABLE_YAML_PAGE': page.path},
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });
}
