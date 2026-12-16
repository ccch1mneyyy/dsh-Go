// What an agent waits for the person to decide, shown where the person is: on the hive
// page, in the room, in the agent's panel. A permission is given or refused with one tap;
// a question is answered with one of its choices or in the person's own words. Without
// this the work stands still unseen, in a conversation nobody has open.
//
// ```
//   等你决定                                                   2
//   ╭ ◉ Codex 等你允许                      登录重构 · 书房电脑 › ╮
//   │ 运行命令                                                  │
//   │ ▏flutter test test/auth                                   │
//   ╰                              拒绝   总是允许   ( 允许 )     ╯
// ```

import 'dart:async';

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/expand_reveal.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';

typedef HiveAskOption = ({String id, String label, String kind});

/// One ask as a page shows it: who, where, what, and what can be answered.
@immutable
class HiveAskView {
  const HiveAskView({
    required this.id,
    required this.cell,
    required this.agent,
    required this.name,
    required this.where,
    required this.permission,
    required this.title,
    this.text,
    this.options = const [],
    this.free = false,
  });

  /// The request's id, unique with [cell].
  final String id;
  final String cell;
  final String agent;
  final String name;

  /// The room and the device it works on, as the person calls them.
  final String where;

  /// A permission; else a question.
  final bool permission;
  final String title;
  final String? text;
  final List<HiveAskOption> options;

  /// A question that also takes the person's own words.
  final bool free;
}

/// What waits for the person in [model], newest device first: all of it, or only what [room]'s
/// members or one [cell] ask.
List<HiveAskView> hiveAsksOf(HiveModel model, {String? room, String? cell}) => [
  for (final each in model.cells.values)
    if ((room == null || each.room == room) && (cell == null || each.id == cell))
      for (final ask in each.asks)
        HiveAskView(
          id: ask.id,
          cell: each.id,
          agent: each.agent,
          name: each.name,
          where: [?model.room(each.room)?.view.title, model.devices[each.device].name].join(' · '),
          permission: ask.kind == 'permission',
          title: ask.title,
          text: ask.text,
          options: ask.options,
          free: ask.free,
        ),
];

/// Sends an answer to the Host the asking agent is on.
Future<bool> answerHiveAsk(HiveModel model, HiveAskView ask, {String? option, String? text}) async {
  final cell = model.cells[ask.cell], watch = cell == null ? null : model.devices[cell.device].watch;
  final session = cell?.session;
  if (watch == null || session == null) return false;
  await watch.answerAsk(session, ask.id, option: option, text: text);
  return true;
}

/// True when the Host took it.
typedef HiveAnswer = Future<bool> Function(HiveAskView ask, {String? option, String? text});

/// Everything that waits for the person, the most recent first; nothing at all when
/// nothing waits. More than [shown] fold behind a line that opens them.
class HiveAsks extends StatefulWidget {
  const HiveAsks({
    super.key,
    required this.asks,
    required this.onAnswer,
    this.onOpen,
    this.shown = 2,
    this.padding = EdgeInsets.zero,
    this.titled = true,
  });

  final List<HiveAskView> asks;
  final HiveAnswer onAnswer;

  /// Into the conversation of the one that asks.
  final ValueChanged<HiveAskView>? onOpen;
  final int shown;
  final EdgeInsetsGeometry padding;

  /// With 「等你决定」 above; a place that says so itself goes without.
  final bool titled;

  @override
  State<HiveAsks> createState() => _HiveAsksState();
}

class _HiveAsksState extends State<HiveAsks> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), asks = widget.asks;
    final more = asks.length - widget.shown;
    final listed = _all || more <= 0 ? asks : asks.take(widget.shown).toList();
    return ExpandReveal(
      open: asks.isNotEmpty,
      child: Padding(
        padding: widget.padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.titled)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.hiveAsksTitle,
                        style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
                      ),
                    ),
                    if (asks.length > 1)
                      Text(
                        '${asks.length}',
                        style: AppType.tabular(
                          theme.textTheme.labelMedium!.copyWith(color: DshColors.of(context).textTertiary),
                        ),
                      ),
                  ],
                ),
              ),
            for (final (index, ask) in listed.indexed)
              Padding(
                key: ValueKey('${ask.cell} ${ask.id}'),
                padding: EdgeInsets.only(top: index == 0 ? 0 : 8),
                child: HiveAskCard(
                  ask: ask,
                  onAnswer: widget.onAnswer,
                  onOpen: widget.onOpen == null ? null : () => widget.onOpen!(ask),
                ),
              ),
            if (more > 0 && !_all)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(onPressed: () => setState(() => _all = true), child: Text(l10n.hiveAsksMore(more))),
              ),
          ],
        ),
      ),
    );
  }
}

class HiveAskCard extends StatefulWidget {
  const HiveAskCard({super.key, required this.ask, required this.onAnswer, this.onOpen});

  final HiveAskView ask;
  final HiveAnswer onAnswer;
  final VoidCallback? onOpen;

  @override
  State<HiveAskCard> createState() => _HiveAskCardState();
}

class _HiveAskCardState extends State<HiveAskCard> {
  /// The option being sent; '' for the person's own words.
  String? _sending;
  bool _failed = false;

  Future<bool> _answer({String? option, String? text}) async {
    if (_sending != null) return false;
    setState(() {
      _sending = option ?? '';
      _failed = false;
    });
    var taken = false;
    try {
      taken = await widget.onAnswer(widget.ask, option: option, text: text);
    } catch (_) {
      // Said below: the card stays to be answered again.
    }
    if (!mounted) return taken;
    setState(() {
      _sending = null;
      _failed = !taken;
    });
    if (taken) Feel.tap();
    return taken;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final ask = widget.ask, busy = _sending != null;
    HiveAskOption? first(String kind) => ask.options.where((option) => option.kind.startsWith(kind)).firstOrNull;
    final once =
        ask.options.where((option) => option.kind == 'allow-once' || option.kind == 'allow_once').firstOrNull ??
        first('allow');
    final always = ask.options
        .where((option) => option.kind == 'allow-always' || option.kind == 'allow_always')
        .firstOrNull;
    final reject = first('reject');
    // Whatever a backend offers beyond those three stays reachable.
    final others = ask.permission
        ? [
            for (final option in ask.options)
              if (option != once && option != always && option != reject) option,
          ]
        : ask.options;
    Widget spinner(Color color) =>
        SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2, color: color));
    final compact = FilledButton.styleFrom(
      minimumSize: const Size(0, 36),
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      textStyle: theme.textTheme.labelLarge,
    );
    return Semantics(
      container: true,
      label: '${ask.name}，${ask.permission ? l10n.hiveAskWantsLeave : l10n.hiveAskAsksYou}，${ask.title}',
      child: HivePane(
        solid: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 8,
                children: [
                  HiveMark(ask.agent, name: ask.name, size: 22),
                  // Who and what comes whole; where it is gives way.
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: ask.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          TextSpan(
                            text: '  ${ask.permission ? l10n.hiveAskWantsLeave : l10n.hiveAskAsksYou}',
                            style: TextStyle(color: scheme.primary),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      ask.where,
                      maxLines: 1,
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                    ),
                  ),
                  if (widget.onOpen != null)
                    IconButton(
                      tooltip: l10n.hiveOpenChat,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                      padding: EdgeInsets.zero,
                      iconSize: 13,
                      onPressed: widget.onOpen,
                      icon: Icon(AppIcons.disclosure, color: colors.textTertiary),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                ask.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (ask.text case final text? when text.isNotEmpty) ...[
                const SizedBox(height: 6),
                if (ask.permission)
                  // What exactly it would do, as it would be typed.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.05),
                      borderRadius: AppShape.radiusSm,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
                      child: Text(
                        text,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.mono(size: 12.5, color: scheme.onSurface),
                      ),
                    ),
                  )
                else
                  Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
              ],
              if (others.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final option in others)
                      Opacity(
                        opacity: busy && _sending != option.id ? 0.5 : 1,
                        child: HiveKey(
                          label: option.label,
                          height: 36,
                          on: _sending == option.id,
                          onTap: () => unawaited(_answer(option: option.id)),
                        ),
                      ),
                  ],
                ),
              ],
              if (!ask.permission && ask.free) ...[
                const SizedBox(height: 10),
                HiveInput(
                  hint: l10n.hiveAskOwnWords,
                  onSend: (text) => _answer(text: text),
                ),
              ],
              if (ask.permission && (once != null || always != null || reject != null)) ...[
                const SizedBox(height: 10),
                Row(
                  spacing: 6,
                  children: [
                    const Spacer(),
                    if (reject case final reject?)
                      TextButton(
                        style: compact.copyWith(foregroundColor: WidgetStatePropertyAll(scheme.onSurfaceVariant)),
                        onPressed: busy ? null : () => unawaited(_answer(option: reject.id)),
                        child: _sending == reject.id ? spinner(scheme.onSurfaceVariant) : Text(l10n.hiveAskDeny),
                      ),
                    if (always case final always?)
                      FilledButton.tonal(
                        style: compact,
                        onPressed: busy ? null : () => unawaited(_answer(option: always.id)),
                        child: _sending == always.id ? spinner(scheme.onSecondaryContainer) : Text(l10n.hiveAskAlways),
                      ),
                    if (once case final once?)
                      FilledButton(
                        style: compact,
                        onPressed: busy ? null : () => unawaited(_answer(option: once.id)),
                        child: _sending == once.id ? spinner(scheme.onPrimary) : Text(l10n.hiveAskAllow),
                      ),
                  ],
                ),
              ],
              ExpandReveal(
                open: _failed,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(l10n.hiveAskFailed, style: theme.textTheme.bodySmall?.copyWith(color: colors.warning)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
