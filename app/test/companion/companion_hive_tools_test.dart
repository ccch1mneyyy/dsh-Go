// Tests Companion Super Agent Hive tools, two-tier approval/bypass gate,
// capability backward-compat gating, CompanionHive._refresh() member sync,
// and Light Mode tool observability + interactive approval flow.
import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/companion/companion_hive_tools.dart';
import 'package:dsh_app/companion/companion_light.dart';
import 'package:dsh_app/state/agent_known_state.dart';
import 'package:dsh_app/state/agent_settings_state.dart';
import 'package:dsh_app/state/companion_agent_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'companion_hive_support.dart';

http.Response _sseMessage({
  String? text,
  List<({String id, String name, Map<String, Object?> input})> toolUses = const [],
  String? stopReason,
}) {
  final events = <Map<String, Object?>>[
    {
      'type': 'message_start',
      'message': {
        'id': 'm',
        'role': 'assistant',
        'content': <Object?>[],
        'usage': {'input_tokens': 1, 'output_tokens': 0},
      },
    },
  ];
  var index = 0;
  if (text != null) {
    events.addAll([
      {
        'type': 'content_block_start',
        'index': index,
        'content_block': {'type': 'text', 'text': ''},
      },
      {
        'type': 'content_block_delta',
        'index': index,
        'delta': {'type': 'text_delta', 'text': text},
      },
      {'type': 'content_block_stop', 'index': index},
    ]);
    index++;
  }
  for (final tool in toolUses) {
    events.addAll([
      {
        'type': 'content_block_start',
        'index': index,
        'content_block': {'type': 'tool_use', 'id': tool.id, 'name': tool.name, 'input': <String, Object?>{}},
      },
      {
        'type': 'content_block_delta',
        'index': index,
        'delta': {'type': 'input_json_delta', 'partial_json': jsonEncode(tool.input)},
      },
      {'type': 'content_block_stop', 'index': index},
    ]);
    index++;
  }
  events.addAll([
    {
      'type': 'message_delta',
      'delta': {'stop_reason': stopReason ?? (toolUses.isNotEmpty ? 'tool_use' : 'end_turn')},
      'usage': {'input_tokens': 1, 'cache_read_input_tokens': 0, 'cache_creation_input_tokens': 0, 'output_tokens': 1},
    },
    {'type': 'message_stop'},
  ]);
  return http.Response.bytes(
    utf8.encode([for (final event in events) 'event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n'].join()),
    200,
    headers: {'content-type': 'text/event-stream; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestRoom room;
  late TestWatch pcWatch;
  late TestWatch phoneWatch;
  late List<HiveSession> sessions;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestCompanion.now = testMorning;
    pcWatch = TestWatch();
    phoneWatch = TestWatch();
    room = TestRoom('r1', '架构重构', const [], () => TestCompanion.now)
      ..addSeatRecord(
        id: 'claude',
        agent: 'claude',
        name: '前端',
        model: 'claude-sonnet-4-6',
        effort: 'medium',
        cwd: '/work/app/web',
        mode: 'default',
      )
      ..addSeatRecord(
        id: 'claude-2',
        agent: 'claude',
        name: '后端',
        model: 'claude-opus-4-6',
        effort: 'high',
        cwd: '/work/app/server',
        mode: 'acceptEdits',
      )
      ..addSeatRecord(id: 'codex', agent: 'codex', name: '测试')
      ..say('you', '一起把登录模块重做');
    sessions = [
      testSession(
        'claude/s1',
        room: 'r1',
        seat: 'claude',
        cwd: '/work/app/web',
        busy: true,
        model: 'claude-sonnet-4-6',
        effort: 'medium',
        mode: 'default',
        doing: (name: 'bash', args: {'command': 'npm test'}, title: 'Run tests'),
      ),
      testSession(
        'claude/s2',
        room: 'r1',
        seat: 'claude-2',
        cwd: '/work/app/server',
        waiting: true,
        model: 'claude-opus-4-6',
        effort: 'high',
        mode: 'acceptEdits',
        asks: const [
          (
            id: 'ask-1',
            kind: 'permission',
            title: 'bash',
            text: 'rm -rf build/',
            options: [
              (id: 'allow', label: 'Allow once', kind: 'allow-once'),
              (id: 'deny', label: 'Deny', kind: 'reject'),
            ],
            free: false,
          ),
        ],
      ),
    ];
  });

  List<HiveSource> devices({List<TestRoom>? extraRooms}) => [
    testDevice(HostRef.local, '这台手机', ['dsh'], watch: phoneWatch),
    testDevice(
      testPc,
      '书房电脑',
      ['claude', 'codex'],
      watch: pcWatch,
      rooms: [room, ...?extraRooms],
      sessions: sessions,
    ),
  ];

  CompanionHiveTools buildTools(
    TestCompanion her, {
    String role = 'user',
    bool Function()? autoApprove,
    Future<CompanionHiveApprovalDecision> Function(CompanionHiveApprovalRequest)? requestApproval,
    Future<bool> Function(CompanionHiveApprovalRequest)? confirmApproval,
    Future<void> Function()? onEnableAutoApprove,
    FutureOr<AgentChatDefaults?> Function(HiveSource, String)? agentDefaults,
  }) => CompanionHiveTools(
    hive: her.hive,
    source: {'id': 'line-1', 'role': role},
    helpers: null,
    known: const [KnownAgent(id: 'claude', label: 'Claude Code'), KnownAgent(id: 'codex', label: 'Codex')],
    folder: (device) => device.phone ? '/phone/work' : '/work/app',
    agentDefaults: agentDefaults,
    autoApprove: autoApprove,
    requestApproval: requestApproval,
    confirmApproval: confirmApproval,
    onEnableAutoApprove: onEnableAutoApprove,
    now: () => TestCompanion.now,
    isCurrent: () => true,
  );

  Future<(Map<String, Object?>, CompanionAgentToolResult)> invoke(
    CompanionHiveTools tools,
    String name,
    Map<String, Object?> input, {
    String id = 'call-1',
  }) async {
    final result = await tools.execute(CompanionAgentToolCall(id: id, name: name, input: input));
    return (jsonDecode(result.content) as Map<String, Object?>, result);
  }

  group('upgraded hive_look', () {
    test('overview includes all devices, cached models/efforts, busy counts, and never drops active rooms past 12', () async {
      final her = await TestCompanion.open();
      final extra = <TestRoom>[];
      final extraSessions = <HiveSession>[];
      for (var i = 2; i <= 16; i++) {
        final r = TestRoom('r$i', '活跃群$i', ['codex'], () => TestCompanion.now)..say('you', '干活');
        extra.add(r);
        extraSessions.add(testSession('codex/s$i', room: 'r$i', seat: 'codex', busy: true));
      }
      sessions = [...sessions, ...extraSessions];
      her.devices(devices(extraRooms: extra));

      final tools = buildTools(
        her,
        agentDefaults: (device, backend) {
          if (backend == 'claude') {
            return const AgentChatDefaults(
              loaded: true,
              learned: true,
              model: 'claude-sonnet-4-6',
              effort: 'high',
              models: [
                AgentOption(id: 'claude-sonnet-4-6', label: 'Sonnet 4.6'),
                AgentOption(id: 'claude-opus-4-6', label: 'Opus 4.6'),
              ],
              efforts: [
                AgentOption(id: 'low', label: 'Low'),
                AgentOption(id: 'high', label: 'High'),
              ],
            );
          }
          return const AgentChatDefaults(loaded: true);
        },
      );

      final (data, res) = await invoke(tools, 'hive_look', {});
      expect(res.isError, isFalse);
      expect(res.externalWebContent, isTrue);
      expect(data['hiveAutoApprove'], isFalse);
      expect(data['totalRooms'], 16);
      // All 16 active rooms must be included, never dropped at 12.
      expect((data['rooms']! as List).length, 16);

      final devList = (data['devices']! as List).cast<Map<String, Object?>>();
      expect(devList, hasLength(2));
      final pc = devList.last;
      expect(pc['name'], '书房电脑');
      expect(pc['connected'], isTrue);
      expect(pc['defaultCwd'], '/work/app');
      expect(pc['busyCount'], 16);
      final claude = (pc['agents']! as List).cast<Map<String, Object?>>().firstWhere((a) => a['id'] == 'claude');
      expect(claude['defaultModel'], 'claude-sonnet-4-6');
      expect(claude['defaultEffort'], 'high');
      expect((claude['models']! as List).map((m) => (m as Map)['id']), ['claude-sonnet-4-6', 'claude-opus-4-6']);
      expect((claude['efforts']! as List).map((e) => (e as Map)['id']), ['low', 'high']);
    });

    test('room detail returns structured members, full tasks, pending asks, and limit/fullText messages', () async {
      final her = await TestCompanion.open();
      room
        ..add(
          't1',
          '迁移 API',
          details: '第一行详情\n第二行详细规格',
          steps: ['读代码', '改路由'],
          needs: ['t0'],
          forSeat: 'claude-2',
        )
        ..take('claude', 't1')
        ..change('claude', 't1', {
          'state': 'done',
          'result': '结果摘要\n完整修改清单',
          'made': [
            {'path': 'lib/api.dart', 'size': 512, 'host': 'pc'},
          ],
        });
      for (var i = 1; i <= 25; i++) {
        room.say('claude', '消息 $i 第一行\n消息 $i 第二行');
      }
      her.devices(devices());

      final tools = buildTools(her);
      final (detailDefault, _) = await invoke(tools, 'hive_look', {'room': 'r1'});
      expect(detailDefault['each'], isFalse);
      expect(detailDefault['paused'], isFalse);
      expect(detailDefault['state'], 'waits_for_permission');
      expect(detailDefault['pendingAsks'], 1);

      final members = (detailDefault['members']! as List).cast<Map<String, Object?>>();
      expect(members, hasLength(3));
      final front = members.firstWhere((m) => m['seat'] == 'claude');
      expect(front['name'], '前端');
      expect(front['model'], 'claude-sonnet-4-6');
      expect(front['effort'], 'medium');
      expect(front['cwd'], '/work/app/web');
      expect(front['mode'], 'default');
      expect(front['busy'], isTrue);
      expect((front['doing']! as Map)['name'], 'bash');

      final back = members.firstWhere((m) => m['seat'] == 'claude-2');
      expect(back['waiting'], isTrue);
      expect((back['heldUpAsk']! as Map)['id'], 'ask-1');

      final asks = (detailDefault['asks']! as List).cast<Map<String, Object?>>();
      expect(asks, hasLength(1));
      expect(asks.single['member'], '后端');
      expect(asks.single['text'], 'rm -rf build/');

      final tasks = (detailDefault['tasks']! as List).cast<Map<String, Object?>>();
      expect(tasks.single['id'], 't1');
      expect(tasks.single['for'], '后端');
      expect(tasks.single['needs'], ['t0']);
      expect(tasks.single['steps'], ['读代码', '改路由']);
      expect(((tasks.single['made']! as List).single as Map)['path'], 'lib/api.dart');
      expect(tasks.single['details'], '第一行详情');

      // Default limit is 20 and truncated to headline.
      final recentDefault = (detailDefault['recent']! as List).cast<Map<String, Object?>>();
      expect(recentDefault, hasLength(20));
      expect(recentDefault.last['text'], '消息 25 第一行');

      // fullText: true + custom limit returns full multi-line text and details.
      final (detailFull, _) = await invoke(tools, 'hive_look', {'room': 'r1', 'limit': 3, 'fullText': true});
      final recentFull = (detailFull['recent']! as List).cast<Map<String, Object?>>();
      expect(recentFull, hasLength(3));
      expect(recentFull.last['text'], '消息 25 第一行\n消息 25 第二行');
      final fullTask = (detailFull['tasks']! as List).single as Map<String, Object?>;
      expect(fullTask['details'], '第一行详情\n第二行详细规格');
      expect(fullTask['result'], '结果摘要\n完整修改清单');
    });
  });

  group('multi-instance hive_start & hive_invite', () {
    test('hive_start supports multi-instance same backend via both agents[] and structured members[]', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her);

      // 1. Duplicate agents[] shorthand preserves both instances.
      final (dupOut, dupRes) = await invoke(tools, 'hive_start', {
        'job': '双 Claude 互审',
        'agents': ['Claude', 'Claude'],
        'each': true,
      });
      expect(dupRes.isError, isFalse);
      expect(dupOut['each'], isTrue);
      expect(dupOut['agents'], ['Claude', 'Claude']);
      final firstCall = pcWatch.openCalls.last;
      expect(firstCall['each'], isTrue);
      final firstSpecs = firstCall['members']! as List<RoomMemberSpec>;
      expect(firstSpecs.map((m) => m.agent), ['claude', 'claude']);

      // 2. Structured members[] with custom names/models/efforts/cwd/first + cross-device member.
      final (structOut, structRes) = await invoke(tools, 'hive_start', {
        'job': '全栈重构',
        'title': '全栈组',
        'members': [
          {
            'agent': 'Claude',
            'name': '架构师',
            'model': 'claude-opus-4-6',
            'effort': 'high',
            'cwd': '/work/app/core',
            'first': true,
          },
          {
            'agent': 'Claude',
            'name': '实现者',
            'model': 'claude-sonnet-4-6',
            'effort': 'low',
          },
          {'agent': 'DSH', 'device': '这台手机', 'name': '移动端'},
        ],
      });
      expect(structRes.isError, isFalse);
      expect(structOut['agents'], ['架构师', '实现者', '移动端']);
      final specs = pcWatch.openCalls.last['members']! as List<RoomMemberSpec>;
      expect(specs, hasLength(3));
      expect((specs[0].agent, specs[0].name, specs[0].model, specs[0].effort, specs[0].cwd, specs[0].first), (
        'claude',
        '架构师',
        'claude-opus-4-6',
        'high',
        '/work/app/core',
        true,
      ));
      expect((specs[1].agent, specs[1].name, specs[1].model, specs[1].effort), (
        'claude',
        '实现者',
        'claude-sonnet-4-6',
        'low',
      ));
      expect((specs[2].agent, specs[2].name), ('dsh@local', '移动端'));
    });

    test('hive_invite adds multi-instance configured seats via watch.addSeat and enforces 16-seat cap', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her);

      final (out, res) = await invoke(tools, 'hive_invite', {
        'room': 'r1',
        'members': [
          {'agent': 'Claude', 'name': '审稿员', 'model': 'claude-opus-4-6', 'effort': 'high', 'cwd': '/work/app/docs'},
          {'agent': 'DSH', 'device': '这台手机', 'name': '手机端'},
        ],
      });
      expect(res.isError, isFalse);
      expect(pcWatch.inviteCalls, hasLength(1));
      final invited = pcWatch.inviteCalls.single.members;
      expect(invited.map((m) => (m.agent, m.name, m.model, m.effort, m.cwd)), [
        ('claude', '审稿员', 'claude-opus-4-6', 'high', '/work/app/docs'),
        ('dsh@local', '手机端', null, null, null),
      ]);
      expect((out['added']! as List), hasLength(2));

      // Exceeding 16 seats is rejected before calling watch.addSeat.
      final (tooMany, err) = await invoke(tools, 'hive_invite', {
        'room': 'r1',
        'agents': List.filled(14, 'Codex'),
      });
      expect(err.isError, isTrue);
      expect(tooMany['code'], 'seat_limit_reached');
      expect(pcWatch.inviteCalls, hasLength(1));
    });
  });

  group('hive_kick, hive_member_config, hive_task, hive_delete', () {
    test('hive_kick disambiguates duplicate backends and kicks exact seat/name when approved', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her, autoApprove: () => true);

      // Ambiguous agent name 'Claude' matches both '前端' (claude) and '后端' (claude-2).
      final (ambig, ambigRes) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': 'Claude'});
      expect(ambigRes.isError, isTrue);
      expect(ambig['code'], 'ambiguous_member');
      expect((ambig['candidates']! as List).map((c) => (c as Map)['seat']), ['claude', 'claude-2']);
      expect(pcWatch.asked, isEmpty);

      // Exact custom name removes unambiguous seat.
      final (ok, res) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(res.isError, isFalse);
      expect((ok['removed']! as Map)['seat'], 'claude-2');
      expect(pcWatch.asked.single, ['removeSeat', 'r1', 'claude-2']);
    });

    test('hive_member_config supports model/effort/cwd/mode/reset and explicit clear via empty/null/default', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her, autoApprove: () => true);

      final (cfg, res) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'name': 'UI专家',
        'model': 'claude-opus-4-6',
        'effort': 'high',
        'cwd': '/work/app/ui',
        'mode': 'bypassPermissions',
        'reset': true,
      });
      expect(res.isError, isFalse);
      expect(cfg['reset'], isTrue);
      expect((cfg['before']! as Map)['model'], 'claude-sonnet-4-6');
      expect((cfg['changes']! as Map)['mode'], 'bypassPermissions');
      expect(pcWatch.configCalls.last, containsPair('seat', 'claude'));
      expect(pcWatch.configCalls.last, containsPair('model', 'claude-opus-4-6'));
      expect(pcWatch.configCalls.last, containsPair('effort', 'high'));
      expect(pcWatch.configCalls.last, containsPair('cwd', '/work/app/ui'));
      expect(pcWatch.configCalls.last, containsPair('mode', 'bypassPermissions'));
      expect(pcWatch.configCalls.last, containsPair('reset', true));

      // Clear-to-default using "", null, and "default".
      final (cleared, clearRes) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': 'claude-2',
        'name': '',
        'model': null,
        'effort': 'default',
        'cwd': '',
        'mode': 'default',
      });
      expect(clearRes.isError, isFalse);
      expect(cleared['changes'], {
        'name': null,
        'model': null,
        'effort': null,
        'cwd': null,
        'mode': null,
      });
      final lastCall = pcWatch.configCalls.last;
      expect(lastCall['clearName'], isTrue);
      expect(lastCall['clearModel'], isTrue);
      expect(lastCall['clearEffort'], isTrue);
      expect(lastCall['clearCwd'], isTrue);
      expect(lastCall['clearMode'], isTrue);
    });

    test('hive_task creates and assigns tasks with member disambiguation', () async {
      final her = await TestCompanion.open();
      room.add('t1', '补测试');
      her.devices(devices());
      final tools = buildTools(her);

      final (created, createRes) = await invoke(tools, 'hive_task', {
        'room': 'r1',
        'title': '检查性能',
        'to': '测试',
      });
      expect(createRes.isError, isFalse);
      expect(created['action'], 'create');
      expect(created['toSeat'], 'codex');
      expect(pcWatch.asked.last, ['addTask', 'r1', '检查性能', 'codex']);

      final (assigned, assignRes) = await invoke(tools, 'hive_task', {
        'room': 'r1',
        'action': 'assign',
        'task': 't1',
        'to': '后端',
      });
      expect(assignRes.isError, isFalse);
      expect(assigned['action'], 'assign');
      expect(assigned['task'], 't1');
      expect(assigned['toSeat'], 'claude-2');
      expect(pcWatch.asked.last, ['assign', 'r1', 't1', 'claude-2']);

      final (missing, missingRes) = await invoke(tools, 'hive_task', {
        'room': 'r1',
        'task': 'no-such',
        'to': '测试',
      });
      expect(missingRes.isError, isTrue);
      expect(missing['code'], 'no_such_task');
    });

    test('hive_delete deletes room and removes it from CompanionHive state and card', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      // Watch r1 first so it's in CompanionHiveState and active card.
      await invoke(buildTools(her), 'hive_look', {'room': 'r1', 'watch': true});
      expect(her.state.room('r1'), isNotNull);
      expect(her.state.card?.room, 'r1');

      final (deleted, res) = await invoke(buildTools(her, autoApprove: () => true), 'hive_delete', {'room': 'r1'});
      expect(res.isError, isFalse);
      expect(deleted['deleted'], isTrue);
      expect(pcWatch.asked.single, ['deleteRoom', 'r1']);
      expect(her.state.room('r1'), isNull);
      expect(her.state.card, isNull);
    });
  });

  group('two-tier highest-privilege permission gate', () {
    test('autoApprove == false blocks high-impact and unsolicited actions, allows standard user-requested ops', () async {
      final her = await TestCompanion.open();
      her.devices(devices());

      // Standard user-requested non-destructive config executes directly without prompting.
      var promptCount = 0;
      final standardTools = buildTools(
        her,
        autoApprove: () => false,
        requestApproval: (_) async {
          promptCount++;
          return CompanionHiveApprovalDecision.deny;
        },
      );
      final (_, nonBypass) = await invoke(standardTools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'model': 'claude-opus-4-6',
        'effort': 'high',
        'mode': 'acceptEdits',
      });
      expect(nonBypass.isError, isFalse);
      expect(promptCount, 0);

      // Headless (no approval callback): kick, delete, bypass elevation, and unsolicited turn return needs_approval.
      final headless = buildTools(her, autoApprove: () => false);
      final (kickNeed, kickRes) = await invoke(headless, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(kickRes.isError, isTrue);
      expect(kickNeed['code'], 'needs_approval');
      expect(kickNeed['needs_approval'], isTrue);
      expect(kickNeed['reason'], 'kick_member');

      final (delNeed, delRes) = await invoke(headless, 'hive_delete', {'room': 'r1'});
      expect(delRes.isError, isTrue);
      expect(delNeed['code'], 'needs_approval');
      expect(delNeed['reason'], 'delete_room');

      final (bypassNeed, bypassRes) = await invoke(headless, 'hive_member_config', {
        'room': 'r1',
        'member': '测试',
        'mode': 'full-access',
      });
      expect(bypassRes.isError, isTrue);
      expect(bypassNeed['code'], 'needs_approval');
      expect(bypassNeed['reason'], 'elevate_bypass');
      expect(bypassNeed['targetMode'], 'full-access');

      final (startBypassNeed, startBypassRes) = await invoke(headless, 'hive_start', {
        'job': '直接跑',
        'members': [
          {'agent': 'Claude', 'mode': 'bypassPermissions'},
        ],
      });
      expect(startBypassRes.isError, isTrue);
      expect(startBypassNeed['code'], 'needs_approval');
      expect(startBypassNeed['reason'], 'elevate_bypass');

      final unsolicited = buildTools(her, role: 'assistant', autoApprove: () => false);
      final (unsolNeed, unsolRes) = await invoke(unsolicited, 'hive_task', {'room': 'r1', 'title': '自动加任务'});
      expect(unsolRes.isError, isTrue);
      expect(unsolNeed['code'], 'needs_approval');
      expect(unsolNeed['reason'], 'unsolicited_turn');
      expect(pcWatch.asked.where((call) => call.first != 'configureSeat'), isEmpty);
    });

    test('interactive approval supports deny, allowOnce, enableAutoApprove, and confirmApproval bool callback', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      var autoApprove = false;
      final seenRequests = <CompanionHiveApprovalRequest>[];
      late CompanionHiveApprovalDecision nextDecision;

      final tools = buildTools(
        her,
        autoApprove: () => autoApprove,
        requestApproval: (req) async {
          seenRequests.add(req);
          return nextDecision;
        },
        onEnableAutoApprove: () async => autoApprove = true,
      );

      // 1. Deny blocks execution.
      nextDecision = CompanionHiveApprovalDecision.deny;
      final (denied, deniedRes) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(deniedRes.isError, isTrue);
      expect(denied['code'], 'user_denied');
      expect(denied['denied'], isTrue);
      expect(pcWatch.asked, isEmpty);

      // 2. allowOnce executes once, next call prompts again.
      nextDecision = CompanionHiveApprovalDecision.allowOnce;
      final (_, allowedRes) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(allowedRes.isError, isFalse);
      expect(seenRequests, hasLength(2));
      expect(autoApprove, isFalse);

      // 3. enableAutoApprove enables bypass and executes; subsequent high-impact call skips prompt completely.
      nextDecision = CompanionHiveApprovalDecision.enableAutoApprove;
      final (_, enabledRes) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'mode': 'bypassPermissions',
      });
      expect(enabledRes.isError, isFalse);
      expect(autoApprove, isTrue);
      expect(seenRequests, hasLength(3));

      // Now autoApprove is true -> hive_delete runs directly without prompting!
      final (_, deletedRes) = await invoke(tools, 'hive_delete', {'room': 'r1'});
      expect(deletedRes.isError, isFalse);
      expect(seenRequests, hasLength(3));

      // Also verify 2-way bool confirmApproval callback.
      var confirmedCalls = 0;
      final boolTools = buildTools(
        her,
        autoApprove: () => false,
        confirmApproval: (_) async {
          confirmedCalls++;
          return true;
        },
      );
      final (_, boolRes) = await invoke(boolTools, 'hive_kick', {'room': 'r1', 'member': '测试'});
      expect(boolRes.isError, isFalse);
      expect(confirmedCalls, 1);
    });

    test('companionHiveAutoApproveProvider defaults false and persists across reload', () async {
      final her = await TestCompanion.open();
      final notifier = her.container.read(companionHiveAutoApproveProvider.notifier);
      await notifier.ready;
      expect(her.container.read(companionHiveAutoApproveProvider), isFalse);
      await notifier.set(true);
      expect(her.container.read(companionHiveAutoApproveProvider), isTrue);
      await her.close();

      // Reopen a fresh container reading the same SharedPreferences.
      final her2 = await TestCompanion.open();
      final notifier2 = her2.container.read(companionHiveAutoApproveProvider.notifier);
      await notifier2.ready;
      expect(her2.container.read(companionHiveAutoApproveProvider), isTrue);
      await notifier2.toggle();
      expect(her2.container.read(companionHiveAutoApproveProvider), isFalse);
    });
  });

  group('capability gating & CompanionHive._refresh() agent sync', () {
    test('companionHiveToolAllowedForBridge gates admin tools on cap.hiveAdmin', () {
      for (final name in companionHiveBasicTools) {
        expect(companionHiveToolAllowedForBridge(name, hive: false, hiveAdmin: false), isFalse);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: false), isTrue);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: true), isTrue);
      }
      for (final name in companionHiveAdminTools) {
        expect(companionHiveToolAllowedForBridge(name, hive: false, hiveAdmin: false), isFalse);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: false), isFalse);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: true), isTrue);
      }
      expect(companionHiveToolAllowedForBridge('reminder', hive: false, hiveAdmin: false), isTrue);
    });

    test('CompanionHive._refresh() dynamically syncs agents when members are added, renamed, or kicked', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      await invoke(buildTools(her), 'hive_look', {'room': 'r1', 'watch': true});
      await her.look();
      expect(her.state.room('r1')!.agents, [
        (agent: 'claude', name: '前端'),
        (agent: 'claude', name: '后端'),
        (agent: 'codex', name: '测试'),
      ]);

      // Add a seat and rename an existing seat.
      room
        ..addSeatRecord(id: 'claude-3', agent: 'claude', name: '审稿')
        ..rebindSeatRecord('claude', {'name': 'UI'});
      her.devices(devices());
      await her.look();
      expect(her.state.room('r1')!.agents, [
        (agent: 'claude', name: 'UI'),
        (agent: 'claude', name: '后端'),
        (agent: 'codex', name: '测试'),
        (agent: 'claude', name: '审稿'),
      ]);

      // Kick a seat.
      room.removeSeatRecord('claude-2');
      her.devices(devices());
      await her.look();
      expect(her.state.room('r1')!.agents, [
        (agent: 'claude', name: 'UI'),
        (agent: 'codex', name: '测试'),
        (agent: 'claude', name: '审稿'),
      ]);
    });
  });

  group('Light Mode tool observability & interactive Hive approval', () {
    test('records CompanionLiveTool while running and CompanionLightToolCall with resolved room & approval gate', () async {
      final her = await TestCompanion.open(
        replies: [
          _sseMessage(
            toolUses: [
              (id: 'tc-1', name: 'hive_invite', input: {'room': 'r1', 'agents': ['Codex']}),
              (id: 'tc-2', name: 'hive_kick', input: {'room': 'r1', 'member': '后端'}),
            ],
          ),
          _sseMessage(text: '都处理好啦。'),
        ],
      );
      her.devices(devices());

      final agent = her.container.read(companionAgentProvider);
      final observedLiveTools = <CompanionLiveTool>[];
      CompanionHiveApprovalRequest? observedApproval;
      agent.addListener(() {
        if (agent.liveTool case final live?) {
          if (observedLiveTools.isEmpty || observedLiveTools.last != live) {
            observedLiveTools.add(live);
          }
        }
        if (agent.pendingHiveApproval case final req? when observedApproval == null) {
          observedApproval = req;
          // User taps "开启免审批" on the confirmation card!
          scheduleMicrotask(() {
            her.attachment.resolveHiveApproval(req.id, CompanionHiveApprovalDecision.enableAutoApprove);
          });
        }
      });

      await her.attachment.submit('拉个 Codex 顺便把后端移出去');

      expect(observedLiveTools.map((t) => t.name), containsAll(['hive_invite', 'hive_kick']));
      expect(observedApproval, isNotNull);
      expect(observedApproval!.toolName, 'hive_kick');
      expect(observedApproval!.reason, CompanionHiveApprovalReason.kickMember);
      expect(her.container.read(companionHiveAutoApproveProvider), isTrue);

      // After run finishes, liveTool and pendingHiveApproval are cleared, while lightToolCalls are retained.
      expect(her.attachment.liveTool, isNull);
      expect(her.attachment.pendingHiveApproval, isNull);

      final calls = her.attachment.lightToolCalls;
      expect(calls, hasLength(2));
      expect(calls[0].id, 'tc-1');
      expect(calls[0].name, 'hive_invite');
      expect(calls[0].status, CompanionLightToolStatus.succeeded);
      expect(calls[0].resolvedRoomId, 'r1');
      expect(calls[0].resolvedRoomTitle, '架构重构');
      expect(calls[0].duration, isNotNull);

      expect(calls[1].id, 'tc-2');
      expect(calls[1].name, 'hive_kick');
      expect(calls[1].status, CompanionLightToolStatus.succeeded);
      expect((calls[1].resultJson!['removed']! as Map)['seat'], 'claude-2');
      expect(her.attachment.lightToolCallsBySource.values.single, hasLength(2));
    });

    test('denied interactive approval records CompanionLightToolStatus.denied without mutating Hive', () async {
      final her = await TestCompanion.open(
        replies: [
          _sseMessage(
            toolUses: [
              (id: 'tc-del', name: 'hive_delete', input: {'room': 'r1'}),
            ],
          ),
          _sseMessage(text: '好，那我不删了。'),
        ],
      );
      her.devices(devices());

      final agent = her.container.read(companionAgentProvider);
      agent.addListener(() {
        if (agent.pendingHiveApproval case final req?) {
          scheduleMicrotask(() {
            her.attachment.resolveHiveApproval(req.id, CompanionHiveApprovalDecision.deny);
          });
        }
      });

      await her.attachment.submit('删掉架构重构群');

      expect(pcWatch.asked, isEmpty);
      final call = her.attachment.lightToolCalls.single;
      expect(call.name, 'hive_delete');
      expect(call.status, CompanionLightToolStatus.denied);
      expect(call.resultJson?['code'], 'user_denied');
      expect(call.error, isNotEmpty);
    });
  });
}
