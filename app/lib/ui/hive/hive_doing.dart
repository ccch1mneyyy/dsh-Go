// What an agent does right now, in the words the chats have for tools: 「编辑 cart.js」.

import 'package:dsh_client/dsh_client.dart';

import '../chat/tool_view.dart';
import '../chat/turn_summary.dart';

ToolChatItem _call(HiveDoing doing) => AgentTranscript.callOf(doing.name, doing.args, title: doing.title);

String hiveDoingText(HiveDoing doing) {
  final view = ToolView.of(_call(doing)), path = view.path;
  final about = path == null ? view.command ?? view.summary : path.split(RegExp(r'[/\\\\]')).last;
  return about.isEmpty ? view.verb : '${view.verb} ${headlineOf(about)}';
}

/// Changing something or running something is worth a word on the map; looking is not.
bool hiveDoingShows(HiveDoing doing) => const {ToolKind.edit, ToolKind.command}.contains(toolKindOf(_call(doing)));
