import 'dart:convert';

import 'package:dsh_app/usage/usage_ledger.dart';
import 'package:dsh_app/usage/usage_v4_ledger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('cumulative engine rows', () {
    final midnight = DateTime.utc(2026, 12, 7, 16, 0, 0, 100);
    final justBefore = midnight.subtract(const Duration(milliseconds: 200));
    final today = usageV4Day(midnight);
    final tomorrow = usageV4Day(midnight.add(const Duration(days: 1)));
    final later = usageV4Day(midnight.add(const Duration(days: 2)));

    Map<String, dynamic> row(int n, int input, int output, {int calls = 0}) => {
      'counts': [n, n, 0, 0, 0, 0, n, 0, 0, 0, 0, n, 0],
      'values': [input, output, input, output, input, 0, 0, 0, 0, 0],
      'plugins': [calls, calls, 0, 0, 0, calls, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    };

    List<int> credited(UsageV4Ledger ledger, String key) {
      final day = ledger.days[key];
      final tokens = day?.tokens[UsageTokenSource.engine];
      return [
        tokens?.counts[0] ?? 0,
        tokens?.values[0] ?? 0,
        tokens?.values[1] ?? 0,
        day?.operations[UsageOperation.pluginExecute]?[0] ?? 0,
      ];
    }

    test('a 200 ms midnight skew and two future days survive a restart and repeated pulls', () {
      var ledger = UsageV4Ledger();
      final rows = {today: row(1, 18, 7), tomorrow: row(1, 31, 9), later: row(0, 0, 0, calls: 2)};
      ledger.engineSnapshot(justBefore, 'host', rows);
      expect(ledger.days, isEmpty);
      ledger = UsageV4Ledger.decode(ledger.encode())..engineSnapshot(midnight, 'host', rows);
      expect(credited(ledger, today), [1, 18, 7, 0]);
      expect(ledger.days.keys, [today]);
      ledger.engineSnapshot(midnight, 'host', {...rows, today: row(2, 20, 10)});
      for (final days in [1, 2]) {
        ledger = UsageV4Ledger.decode(ledger.encode());
        ledger.engineSnapshot(midnight.add(Duration(days: days)), 'host', {...rows, today: row(2, 20, 10)});
      }
      expect(credited(ledger, today), [2, 20, 10, 0]);
      expect(credited(ledger, tomorrow), [1, 31, 9, 0]);
      expect(credited(ledger, later), [0, 0, 0, 2]);
    });

    test('separate host epochs, partial replies and clock rollback keep their credited rows', () {
      var ledger = UsageV4Ledger();
      final a = {today: row(1, 18, 7, calls: 2)};
      final b = {today: row(1, 5, 3)};
      ledger.engineSnapshot(midnight, 'A', a);
      ledger.engineSnapshot(midnight, 'B', b);
      ledger.engineSnapshot(justBefore, 'A', {today: row(2, 20, 10, calls: 3)});
      ledger = UsageV4Ledger.decode(ledger.encode());
      ledger.engineSnapshot(midnight, 'B', {});
      ledger.engineSnapshot(midnight, 'A', a);
      ledger.engineSnapshot(midnight, 'B', b);
      expect(credited(ledger, today), [2, 23, 10, 2]);
      ledger.engineSnapshot(midnight, 'A', {today: row(2, 20, 10, calls: 3)});
      ledger.engineSnapshot(midnight, 'A', a);
      ledger.engineSnapshot(midnight, 'A', {today: row(2, 20, 10, calls: 3)});
      expect(credited(ledger, today), [3, 25, 13, 3]);
    });

    test('a time-skewed poll cannot retire credit for a day still on disk', () {
      final rows = {today: row(1, 18, 7)};
      var ledger = UsageV4Ledger()..engineSnapshot(midnight, 'host', rows);
      ledger.engineSnapshot(midnight.add(const Duration(days: 30)), 'host', rows);
      ledger = UsageV4Ledger.decode(ledger.encode())..engineSnapshot(midnight, 'host', rows);
      expect(credited(ledger, today), [1, 18, 7, 0]);
    });

    test('legacy disk rows for a credited day and a never-credited future day migrate separately', () {
      final base = UsageV4Ledger()..engineSnapshot(midnight, 'A', {today: row(1, 18, 7)});
      final raw = jsonDecode(base.encode()) as Map<String, dynamic>;
      final rows = {today: row(1, 18, 7), tomorrow: row(1, 5, 3)};
      raw['engineWatermark'] = {'epoch': 'A', 'rows': rows};
      final ledger = UsageV4Ledger.decode(jsonEncode(raw));
      ledger.engineSnapshot(midnight.add(const Duration(days: 1)), 'A', rows);
      expect(credited(ledger, today), [1, 18, 7, 0]);
      expect(credited(ledger, tomorrow), [1, 5, 3, 0]);
    });

    test('legacy tokens and plugin executions only provide evidence for their own counters', () {
      final both = {today: row(1, 18, 7, calls: 1)};
      for (final first in [row(1, 18, 7), row(0, 0, 0, calls: 1)]) {
        final ledger = UsageV4Ledger()..engineSnapshot(midnight, 'A', {today: first});
        final disk = jsonDecode(ledger.encode()) as Map<String, dynamic>;
        disk['engineWatermark'] = {'epoch': 'A', 'rows': both};
        final restored = UsageV4Ledger.decode(jsonEncode(disk))..engineSnapshot(midnight, 'A', both);
        expect(credited(restored, today), [1, 18, 7, 1]);
        restored.engineSnapshot(midnight, 'A', both);
        expect(credited(restored, today), [1, 18, 7, 1]);
      }
    });

    test('a legacy cumulative vector can prove a minimum above the whole day total', () {
      for (final first in [row(1, 18, 7, calls: 1), row(2, 17, 6, calls: 2)]) {
        final ledger = UsageV4Ledger()..engineSnapshot(midnight, 'prior', {today: first});
        final larger = {today: row(2, 20, 10, calls: 2)};
        final disk = jsonDecode(ledger.encode()) as Map<String, dynamic>;
        disk['engineWatermark'] = {'epoch': 'A', 'rows': larger};
        var restored = UsageV4Ledger.decode(jsonEncode(disk));
        restored = UsageV4Ledger.decode(restored.encode());
        restored.engineSnapshot(midnight, 'A', larger);
        expect(credited(restored, today), [2, 20, 10, 2]);
        restored.engineSnapshot(midnight, 'A', larger);
        expect(credited(restored, today), [2, 20, 10, 2]);
      }
    });

    test('backfill includes day seven, and a sealed or expired date cannot reopen on replay', () {
      final seven = usageV4Day(midnight.subtract(const Duration(days: 7)));
      final eight = usageV4Day(midnight.subtract(const Duration(days: 8)));
      final rows = {seven: row(1, 18, 7), eight: row(1, 22, 4)};
      final ledger = UsageV4Ledger()..engineSnapshot(midnight, 'A', rows);
      expect(credited(ledger, seven), [1, 18, 7, 0]);
      expect(ledger.days.containsKey(eight), isFalse);
      ledger.sealedThrough = seven;
      ledger.days.remove(seven);
      ledger.engineSnapshot(midnight, 'B', rows);
      expect(ledger.days.containsKey(seven), isFalse);
      final after = midnight.add(const Duration(days: 9));
      ledger.due(after);
      ledger.engineSnapshot(after, 'A', {today: row(1, 6, 3)});
      ledger.engineSnapshot(midnight, 'B', {today: row(1, 6, 3)});
      expect(ledger.days, isEmpty);
    });
  });

  test('engine snapshots merge only new counts, including after app restart', () {
    final now = DateTime.utc(2026, 11, 20, 8);
    final ledger = UsageV4Ledger();
    Map<String, dynamic> snapshot(int count) => {
      '2026-11-20': {
        'counts': [count, count, 0, 0, 0, 0, count, 0, 0, 0, 0, count, 0],
        'values': [3 * count, 5 * count, 3 * count, 5 * count, 3 * count, 0, 0, 0, 0, 0],
        'plugins': List<int>.filled(16, 0),
      },
    };
    ledger.engineSnapshot(now, 'one', snapshot(2));
    final restored = UsageV4Ledger.decode(ledger.encode());
    restored.engineSnapshot(now, 'one', snapshot(3));
    restored.engineSnapshot(now, 'one', snapshot(3));
    restored.engineSnapshot(now, 'two', snapshot(1));
    expect(restored.days.values.single.tokens[UsageTokenSource.engine]!.values[1], 20);
  });

  test('source totals stay separate and only ready episodes populate the latency bins', () {
    final now = DateTime.utc(2026, 11, 20, 18);
    final ledger = UsageV4Ledger();
    ledger.token(now, UsageTokenSource.companion, {'outputTokens': 20});
    ledger.token(now, UsageTokenSource.tavern, {'outputTokens': 8}, partial: true);
    ledger.operation(now, UsageOperation.runtimeDirect, UsageOutcome.ready, const Duration(milliseconds: 250));
    ledger.operation(now, UsageOperation.runtimeDirect, UsageOutcome.failed, const Duration(seconds: 200));
    final restored = UsageV4Ledger.decode(ledger.encode()).days.values.single;
    expect(restored.tokens[UsageTokenSource.companion]!.values[1], 20);
    expect(restored.tokens[UsageTokenSource.tavern]!.values[1], 0);
    expect(restored.tokens[UsageTokenSource.tavern]!.values[9], 8);
    expect(restored.operations[UsageOperation.runtimeDirect], [2, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  });

  test('UTC+8 day, explicit zero, missing output, invalid output and matched totals', () {
    final before = DateTime.utc(2026, 11, 20, 15, 59);
    final after = before.add(const Duration(minutes: 1));
    expect(usageV4Day(before.toLocal()), '2026-11-20');
    expect(usageV4Day(after), '2026-11-21');
    final ledger = UsageV4Ledger()..foreground(before);
    ledger.token(before, UsageTokenSource.chatLog, {
      'inputTokens': 10129,
      'outputTokens': 7,
      'cacheReadTokens': 2,
      'cacheWriteTokens': 0,
    });
    ledger.token(before, UsageTokenSource.chatLog, {'inputTokens': 25, 'outputTokens': 0});
    ledger.token(before, UsageTokenSource.chatLog, {'inputTokens': 11});
    ledger.token(before, UsageTokenSource.chatLog, {'outputTokens': -1});
    ledger.token(before, UsageTokenSource.chatLog, null);
    ledger.token(before, UsageTokenSource.chatLog, {'inputTokens': 50, 'outputTokens': 0}, partial: true);
    final day = ledger.days[ledger.due(after).single]!;
    expect(day.tokens[UsageTokenSource.chatLog]!.counts, [6, 3, 0, 1, 2, 0, 1, 1, 1, 2, 1, 2, 0]);
    expect(day.tokens[UsageTokenSource.chatLog]!.values, [10167, 7, 10156, 7, 10165, 2, 0, 1, 50, 0]);
  });

  test('switched off, a day seals the base row only and keeps no device fields', () {
    final day = DateTime.utc(2026, 11, 19, 16);
    final ledger = UsageV4Ledger()..foreground(day);
    ledger.token(day, UsageTokenSource.chatLog, {'inputTokens': 10, 'outputTokens': 2});
    final key = ledger.due(day.add(const Duration(days: 1))).single;
    final sealed = jsonDecode(
      ledger.days[key]!.seal(
        key,
        const UsageDevice(app: '1.0.21', maker: 'vivo', model: 'v2405a', rom: 'originos'),
        dailyOnly: true,
      ),
    ) as Map<String, Object?>;
    expect(sealed['base'], [1, 1]);
    expect(sealed.keys, isNot(contains('chat_log')));
    expect(sealed.keys, isNot(contains('extra')));
    expect([sealed['maker'], sealed['model'], sealed['rom']], ['', '', '']);
  });

  test('onlyDaily keeps the install id and the foreground flags, dropping the rest', () {
    final day = DateTime.utc(2026, 11, 19, 16);
    final ledger = UsageV4Ledger()..foreground(day);
    ledger.token(day, UsageTokenSource.chatLog, {'inputTokens': 10, 'outputTokens': 2});
    ledger.operation(day, UsageOperation.crash, UsageOutcome.failed, Duration.zero);
    final iid = ledger.days.values.single.iid;
    final kept = UsageV4Ledger.decode(ledger.onlyDaily().encode()).days.values.single;
    expect((kept.iid, kept.foreground, kept.first), (iid, true, true));
    expect(kept.tokens[UsageTokenSource.chatLog]!.counts[0], 0);
    expect(kept.operations, isEmpty);
  });

  test('a sealed day persists unchanged across retries, metadata changes and a clock rollback', () {
    final day = DateTime.utc(2026, 11, 19, 16);
    final next = day.add(const Duration(days: 1));
    final ledger = UsageV4Ledger()..foreground(day);
    final key = ledger.due(next).single;
    final sealed = ledger.days[key]!.seal(key, const UsageDevice(app: '1.0.21'));
    expect((jsonDecode(sealed) as Map)['base'], [1, 1]);
    final restored = UsageV4Ledger.decode(ledger.encode());
    restored.token(day, UsageTokenSource.chatLog, {'outputTokens': 10});
    expect(restored.days[key]!.seal(key, const UsageDevice(app: '2.0.0')), sealed);
    restored.days.remove(key);
    restored.foreground(day);
    expect(restored.days, isEmpty);
    restored.foreground(next);
    expect(restored.days.values.single.first, isFalse);
    expect(restored.days.values.single.iid, ledger.days[key]!.iid);
    final rotated = day.add(const Duration(days: 90));
    restored.foreground(rotated);
    final newest = restored.days[usageV4Day(rotated)]!;
    expect(newest.first, isFalse);
    expect(newest.iid, isNot(ledger.days[key]!.iid));
  });
}
