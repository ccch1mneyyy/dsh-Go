// What another agent said to this one, as in a group chat: its mark beside its
// words. It is neither the person's nor this agent's, so it takes the left side
// like a reply but sits in a bubble of its own. An answer quotes what was asked,
// because that may be a while ago. The marks are the only colour.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../common/expand_reveal.dart';
import '../../common/text_shimmer.dart';
import '../../theme/theme.dart';
import '../agent/agent_mark.dart';
import '../chat_rows.dart';
import '../empty_actions.dart' show quietCardRim;
import '../render/markdown_body.dart';
import '../tool_view.dart';
import 'stream_row.dart';

/// The backend an address or an agent name belongs to (`codex/01a…`, `codex`).
String _backendOf(String address) => address.split('/').first;

/// What people call the agent at [address].
String peerName(String address) => switch (_backendOf(address)) {
  AgentMark.dshId || 'acp:dsh' => 'DSH',
  'claude' => 'Claude',
  'codex' => 'Codex',
  'acp:agy' => 'Antigravity',
  final other => other.startsWith('acp:') ? other.substring(4) : other,
};

/// The mark of the agent at [address], for a tool row that is about it.
Widget peerMark(String address, {required double size}) =>
    AgentMark(id: _backendOf(address), label: peerName(address), size: size, quiet: true);

/// What this agent asked as [ask] (`a7`), from its own `send` call in [items].
String? askedIn(List<ChatItem> items, String ask) {
  for (final item in items.reversed) {
    if (item is! ToolChatItem || item.name != 'peers_send' || !item.resultText.startsWith('$ask is with ')) continue;
    return ToolView.of(item).arg('message');
  }
  return null;
}

/// Lighter than the page in both themes, so a bubble lifts off a wallpaper instead of greying it.
Color _bubbleFill(ThemeData theme, {bool own = false}) =>
    Colors.white.withValues(alpha: theme.brightness == Brightness.dark ? (own ? 0.035 : 0.08) : (own ? 0.28 : 0.62));

/// The corner by the mark is the bubble's tail.
ShapeBorder _bubbleShape(ThemeData theme) => RoundedSuperellipseBorder(
  borderRadius: const BorderRadius.only(
    topLeft: Radius.circular(AppShape.xs),
    topRight: Radius.circular(AppShape.lg),
    bottomLeft: Radius.circular(AppShape.lg),
    bottomRight: Radius.circular(AppShape.lg),
  ),
  side: BorderSide(color: quietCardRim(theme), width: 0.5),
);

class PeerMessages extends StatelessWidget {
  const PeerMessages({super.key, required this.messages, required this.items});

  final List<PeerMessage> messages;

  /// The conversation, to find what an answer is to.
  final List<ChatItem> items;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, message) in messages.indexed) ...[
        if (index > 0) const SizedBox(height: 14),
        _PeerBubble(message: message, items: items),
      ],
      const SizedBox(height: 8),
    ],
  );
}

class _PeerBubble extends StatefulWidget {
  const _PeerBubble({required this.message, required this.items, this.speaker, this.goesOn = false});

  final PeerMessage message;
  final List<ChatItem> items;

  /// Who says it, when that is this conversation's own agent.
  final String? speaker;

  /// The one before was this speaker's too, so who it is need not be said again.
  final bool goesOn;

  @override
  State<_PeerBubble> createState() => _PeerBubbleState();
}

class _PeerBubbleState extends State<_PeerBubble> {
  late final String? _question = switch (widget.message) {
    PeerMessage(kind: PeerMessageKind.answer || PeerMessageKind.noAnswer, :final ask?) => askedIn(widget.items, ask),
    _ => null,
  };
  late final bool _long = widget.message.text.length > 420 || '\n'.allMatches(widget.message.text).length > 10;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final message = widget.message, speaker = widget.speaker ?? message.address;
    final name = peerName(speaker);
    final quiet = message.kind == PeerMessageKind.noAnswer;
    final muted = theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary);
    return Semantics(
      container: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.goesOn
              ? const SizedBox(width: 28)
              : Opacity(opacity: quiet ? 0.55 : 1, child: peerMark(speaker, size: 28)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: widget.goesOn ? 22 : 28,
                  child: Row(
                    children: [
                      if (!widget.goesOn) ...[
                        Text(name, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 6),
                      ],
                      Text(switch ((message.kind, widget.speaker)) {
                        (PeerMessageKind.ask, null) => l10n.peersAsks,
                        (PeerMessageKind.answer, null) => l10n.peersAnswers,
                        (PeerMessageKind.note, null) => l10n.peersNotes,
                        (PeerMessageKind.noAnswer, _) => l10n.peersSilent,
                        // Its own words say whom they are for: there may be several here.
                        (PeerMessageKind.ask, _) => l10n.peersAsk(peerName(message.address)),
                        (PeerMessageKind.answer, _) => l10n.peersReplyTo(peerName(message.address)),
                        (PeerMessageKind.note, _) => l10n.peersTell(peerName(message.address)),
                      }, style: muted),
                    ],
                  ),
                ),
                if (quiet) ...[
                  if (_question case final question?) _Quote(text: question),
                  if (message.text.isNotEmpty) Text(message.text, style: muted),
                ] else
                  Padding(padding: const EdgeInsets.only(top: 2, right: 20), child: _bubble(theme)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(ThemeData theme) {
    final body = MarkdownBody(text: widget.message.text, selectable: false);
    final folded = _long && !_open;
    return Material(
      // This agent's own words in a talk are fainter: the other's are what is new.
      color: _bubbleFill(theme, own: widget.speaker != null),
      shape: _bubbleShape(theme),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _long ? () => setState(() => _open = !_open) : null,
        child: AnimatedSize(
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.std,
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_question case final question?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _Quote(text: question),
                  ),
                if (folded) ...[
                  Text(
                    widget.message.headline,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        context.l10n.peersWhole(widget.message.length ?? widget.message.text.length),
                        style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
                      ),
                      const SizedBox(width: 4),
                      const StreamChevron(open: false),
                    ],
                  ),
                ] else
                  body,
                if (widget.message.length case final length? when !folded)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      context.l10n.peersCut(length - widget.message.text.length, peerName(widget.message.address)),
                      style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One line of what was asked, behind a hairline.
class _Quote extends StatelessWidget {
  const _Quote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: colors.textTertiary.withValues(alpha: 0.4), width: 2)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Text(
          text.replaceAll(RegExp(r'\s+'), ' '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.textTertiary),
        ),
      ),
    );
  }
}

/// A talk with other agents inside one turn. While it goes on it is a small group
/// chat, with whoever is thinking shown typing; once it is over it folds into a
/// line, who and the last word, that opens again at a tap. Nothing is drawn as
/// this agent's reply, so the answer below stays the answer.
class PeerTalk extends StatefulWidget {
  const PeerTalk({super.key, required this.row, required this.self});

  final PeerTalkRow row;

  /// The backend whose conversation this is, for its own lines.
  final String self;

  @override
  State<PeerTalk> createState() => _PeerTalkState();
}

class _PeerTalkState extends State<PeerTalk> {
  /// What the person chose; until then it is open while it goes on.
  bool? _chosen;

  String _speaker(PeerLine line) => line.mine ? '' : line.message.address;

  Widget _bubble(PeerLine line, {bool goesOn = false}) =>
      _PeerBubble(message: line.message, items: const [], speaker: line.mine ? widget.self : null, goesOn: goesOn);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final row = widget.row;
    final before = row.earlier.isEmpty ? const <PeerLine>[] : peerTalkOf(row.earlier);
    final lines = peerTalkOf(row.tools, before: before);
    final others = {
      for (final line in lines)
        if (line.message.address.isNotEmpty) _backendOf(line.message.address): peerName(line.message.address),
    };
    final waiting = row.tools.last.name == 'peers_wait' && ToolView.of(row.tools.last).isActive;
    final awaited = waiting ? peersAwaited([...before, ...lines]) : const <String>{};
    if (others.isEmpty) others.addAll({for (final address in awaited) _backendOf(address): peerName(address)});
    String together(Iterable<String> names) => names.toSet().join(l10n.botsNameSeparator);
    final open = _chosen ?? row.live;
    final last = switch (lines.lastOrNull) {
      final line? => l10n.peersSays(peerName(line.mine ? widget.self : line.message.address), line.message.headline),
      null => '',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: StreamRowFrame(
            onTap: () => setState(() => _chosen = !open),
            child: Row(
              children: [
                _Marks(ids: [widget.self, ...others.keys]),
                const SizedBox(width: StreamRow.gap),
                TextShimmer(
                  awaited.isNotEmpty
                      ? l10n.peersWaiting(together(awaited.map(peerName)))
                      : others.isNotEmpty
                      ? l10n.peersTalk(together(others.values))
                      : l10n.peersToolWait,
                  style: StreamRow.label(context),
                  active: row.live,
                  exclusive: true,
                ),
                if (last.isNotEmpty && !open) ...[
                  const StreamDot(),
                  Expanded(
                    child: Text(last, maxLines: 1, overflow: TextOverflow.ellipsis, style: StreamRow.detail(context)),
                  ),
                ] else
                  const Spacer(),
                const SizedBox(width: 8),
                StreamChevron(open: open),
              ],
            ),
          ),
        ),
        ExpandReveal(
          open: open,
          child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, line) in lines.indexed)
                  if (index > 0 && _speaker(lines[index - 1]) == _speaker(line)) ...[
                    const SizedBox(height: 6),
                    _bubble(line, goesOn: true),
                  ] else ...[
                    if (index > 0) const SizedBox(height: 12),
                    _bubble(line),
                  ],
                for (final (index, address) in awaited.indexed) ...[
                  if (index > 0 || lines.isNotEmpty) const SizedBox(height: 12),
                  _Typing(address: address),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Another agent at work on its answer.
class _Typing extends StatefulWidget {
  const _Typing({required this.address});

  final String address;

  @override
  State<_Typing> createState() => _TypingState();
}

class _TypingState extends State<_Typing> with SingleTickerProviderStateMixin {
  late final _beat = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppMotion.reduced(context) ? _beat.stop() : _beat.repeat();
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: context.l10n.peersWaiting(peerName(widget.address)),
      excludeSemantics: true,
      child: Row(
        children: [
          peerMark(widget.address, size: 28),
          const SizedBox(width: 10),
          DecoratedBox(
            decoration: ShapeDecoration(color: _bubbleFill(theme), shape: _bubbleShape(theme)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: RepaintBoundary(
                child: CustomPaint(
                  size: const Size(28, 8),
                  painter: _DotsPainter(_beat, DshColors.of(context).textTertiary),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Three dots rising one after another.
class _DotsPainter extends CustomPainter {
  _DotsPainter(this.beat, this.color) : super(repaint: beat);

  final Animation<double> beat;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var i = 0; i < 3; i++) {
      // Up and down again within two fifths of the beat, each a little after the one before.
      final at = (beat.value - i * 0.16) % 1;
      final lift = at < 0.4 ? Curves.easeInOut.transform(1 - (at / 0.2 - 1).abs()) : 0.0;
      paint.color = color.withValues(alpha: 0.45 + 0.55 * lift);
      canvas.drawCircle(Offset(3 + i * 11, size.height - 3 - 2.5 * lift), 3, paint);
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => old.color != color;
}

/// The marks of those talking, each a little over the one before.
class _Marks extends StatelessWidget {
  const _Marks({required this.ids});

  static const _step = 19.0;
  final List<String> ids;

  @override
  Widget build(BuildContext context) {
    final shown = ids.take(3).toList();
    final page = Theme.of(context).colorScheme.surface;
    return SizedBox(
      width: StreamRow.lead + _step * (shown.length - 1),
      height: StreamRow.lead,
      child: Stack(
        children: [
          for (final (index, id) in shown.indexed)
            Positioned(
              left: _step * index,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: page,
                  borderRadius: BorderRadius.circular(StreamRow.lead * 0.3 + 1),
                  border: Border.all(color: page, width: 1),
                ),
                child: peerMark(id, size: StreamRow.lead - 2),
              ),
            ),
        ],
      ),
    );
  }
}
