/// What another agent said to this one, taken out of the words the Host wraps
/// it in for the model (`lib/agents/peers.js` writes them; its tests and this
/// file's hold the two together).
library;

import 'json.dart';
import 'transcript.dart';

enum PeerMessageKind {
  /// It wants an answer.
  ask,

  /// What came of an ask of this agent's.
  answer,

  /// It ended, or could not go on, without answering.
  noAnswer,
  note,
}

class PeerMessage {
  const PeerMessage({
    required this.kind,
    required this.label,
    required this.address,
    required this.text,
    this.ask,
    this.length,
  });

  final PeerMessageKind kind;

  /// The agent as the Host calls it (`Claude Agent`, `Codex`, `DSH`).
  final String label;

  /// Its session: `claude/…`, `codex/…`, `dsh/…`.
  final String address;

  /// The ask this is, or is about (`a7`).
  final String? ask;
  final String text;

  /// Its point: agents are told to put it in the first line. Plain, for a glance.
  String get headline => headlineOf(text);

  /// How long the whole of it is, when [text] is only its beginning.
  final int? length;

  static final _starts = RegExp(
    r'^(?:'
    r'(?<ask>a\d+) from (?<asker>.+?) \((?<askerAt>\S+)\), another agent working for the same person:\n\n'
    r'|A note from (?<noter>.+?) \((?<noterAt>\S+)\):\n'
    r'|(?<answerer>.+?) \((?<answererAt>\S+)\) (?:'
    r'answered (?<answered>a\d+):\n\n'
    r'|(?:ended its turn without answering|was stopped before it could answer) (?<missed>a\d+)\.'
    r'|could not answer (?<failed>a\d+): )'
    r')',
    multiLine: true,
  );

  /// How the Host tells the model to answer, which is nobody else's business.
  static final _how = RegExp(
    r'\n\n(?:What you say last in this turn goes back as the answer\.|Answer with send\(reply_to: "a\d+"\) before you go on\.|Still open: )[^\n]*\s*$',
  );

  static final _cut = RegExp(r'\n\n… \(cut; read\(from: "a\d+"\) gives all (\d+) characters\)\s*$');

  /// The messages in an input the Host delivered for other agents; empty when
  /// [requestId] is somebody's own words.
  static List<PeerMessage> of(String? requestId, String input) =>
      requestId == null || !requestId.startsWith('peer-') ? const [] : parse(input);

  /// The messages anywhere in [input], such as what `wait` came back with.
  static List<PeerMessage> parse(String input) {
    final starts = _starts.allMatches(input).toList(growable: false);
    return [
      for (final (index, start) in starts.indexed)
        () {
          final end = index + 1 < starts.length ? starts[index + 1].start : input.length;
          final text = input.substring(start.end, end).trimRight().replaceFirst(_how, '');
          final cut = _cut.firstMatch(text);
          final ask = start.namedGroup('ask') ?? start.namedGroup('answered');
          final silent = start.namedGroup('missed') ?? start.namedGroup('failed');
          return PeerMessage(
            kind: switch (start) {
              _ when start.namedGroup('ask') != null => PeerMessageKind.ask,
              _ when start.namedGroup('answered') != null => PeerMessageKind.answer,
              _ when silent != null => PeerMessageKind.noAnswer,
              _ => PeerMessageKind.note,
            },
            label: (start.namedGroup('asker') ?? start.namedGroup('noter') ?? start.namedGroup('answerer'))!,
            address: (start.namedGroup('askerAt') ?? start.namedGroup('noterAt') ?? start.namedGroup('answererAt'))!,
            ask: ask ?? silent,
            text: cut == null ? text : text.substring(0, cut.start),
            length: cut == null ? null : int.parse(cut.group(1)!),
          );
        }(),
    ];
  }
}

/// The first line of [text], without Markdown's marks.
String headlineOf(String text) {
  final line = text.split('\n').map((line) => line.trim()).firstWhere((line) => line.isNotEmpty, orElse: () => '');
  return line.replaceFirst(RegExp(r'^(?:#{1,6}|[-*>]|\d+[.)])\s+'), '').replaceAll(RegExp(r'\*\*|__|`'), '');
}

/// One line of a talk between agents; [mine] when this conversation's agent
/// said it, and [message] then names who it was said to.
typedef PeerLine = ({bool mine, PeerMessage message});

final _sent = RegExp(r'^(?:(a\d+) is with|Left for|a\d+ is answered, back to) (.+) \((\S+)\)[.;]');

/// What a run of the peer tools (`peers_send`, `peers_wait`…) said, in order;
/// [before] is what was said earlier, where an ask answered here may be.
List<PeerLine> peerTalkOf(Iterable<ToolChatItem> tools, {List<PeerLine> before = const []}) {
  final lines = <PeerLine>[];
  for (final tool in tools) {
    if (tool.status == ToolStatus.failed || tool.status == ToolStatus.denied) continue;
    if (tool.name == 'peers_wait') {
      for (final message in PeerMessage.parse(tool.resultText)) {
        // One that is still unanswered is handed over again.
        final again =
            message.ask != null &&
            lines.any((line) => !line.mine && line.message.ask == message.ask && line.message.kind == message.kind);
        if (again) continue;
        lines.add((mine: false, message: message));
      }
    }
    if (tool.name != 'peers_send') continue;
    final args = asMapOrEmpty(tryDecodeJson(tool.arguments));
    final text = asString(args['message']);
    if (text == null || text.isEmpty) continue;
    final replyTo = asString(args['reply_to']);
    final asked = replyTo == null
        ? null
        : before.followedBy(lines).where((line) => !line.mine && line.message.ask == replyTo).firstOrNull?.message;
    final sent = _sent.firstMatch(tool.resultText);
    final to = asked?.address ?? sent?.group(3) ?? asString(args['to']) ?? '';
    lines.add((
      mine: true,
      message: PeerMessage(
        kind: replyTo != null
            ? PeerMessageKind.answer
            : args['expect_reply'] == false
            ? PeerMessageKind.note
            : PeerMessageKind.ask,
        label: asked?.label ?? sent?.group(2) ?? to,
        address: to,
        ask: replyTo ?? sent?.group(1),
        text: text,
      ),
    ));
  }
  return lines;
}

/// The addresses this agent asked in [lines] and has not heard from.
Set<String> peersAwaited(List<PeerLine> lines) {
  final settled = {
    for (final line in lines)
      if (!line.mine && line.message.kind != PeerMessageKind.ask) line.message.ask,
  };
  return {
    for (final line in lines)
      if (line.mine && line.message.kind == PeerMessageKind.ask && !settled.contains(line.message.ask))
        line.message.address,
  };
}
