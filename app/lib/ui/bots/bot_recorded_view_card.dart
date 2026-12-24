// DS Bot's recorded show_view is never an interactive tool request.
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../chat/dsh_ui/dsh_ui_model.dart';
import '../chat/dsh_ui/dsh_ui_widgets.dart' show DshUiNodeView;
import '../chat/widgets/chat_card.dart';
import '../theme/app_icons.dart';
import 'install_card.dart' show dsBotWebOpenerProvider;

class BotRecordedViewCard extends ConsumerWidget {
  const BotRecordedViewCard({super.key, required this.record});
  final DsBotRecordedView record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final content = _recorded(record.view, 0, [0]);
    return ChatCard(
      icon: AppIcons.panel,
      title: record.title.isEmpty ? context.l10n.botsViewDetails : record.title,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
          child:
              content ??
              TextButton(
                onPressed: () => ref.read(dsBotWebOpenerProvider)(context, ref),
                child: Text(context.l10n.commonOpenInWeb),
              ),
        ),
      ],
    );
  }
}

// Deep View and the native card dialect are different. Project only static content we
// understand; unsupported cards keep their title and the existing web fallback, not a fake answer.
Widget? _recorded(Object? raw, int depth, List<int> count) {
  if (raw is! Map<String, Object?> || depth > 6 || ++count[0] > 40 || raw.containsKey('let')) return null;
  switch (raw['type']) {
    case 'text':
      final text = raw['text'];
      return text is String ? Text(text) : null;
    case 'stack':
    case 'row':
      final nodes = raw['children'];
      if (nodes is! List || nodes.isEmpty || nodes.length > 40 - count[0]) return null;
      final children = <Widget>[];
      for (final node in nodes) {
        final child = _recorded(node, depth + 1, count);
        if (child == null) return null;
        children.add(child);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
    case 'table':
      final columns = raw['columns'], rows = raw['rows'];
      if (columns is! List ||
          rows is! List ||
          columns.isEmpty ||
          columns.length > DshUiProfile.tableColumns ||
          rows.length > DshUiProfile.tableRows)
        return null;
      final labels = <String>[];
      for (final col in columns) {
        final label = col is Map ? col['label'] ?? col['key'] : col;
        if (label is! String || (col is Map && col.containsKey('format'))) return null;
        labels.add(label);
      }
      for (final row in rows) {
        if (row is! List ||
            row.length != labels.length ||
            row.any((v) => v != null && v is! String && v is! num && v is! bool))
          return null;
      }
      final result = dshUiFromJson({'type': 'table', 'columns': labels, 'rows': rows}, profile: DshUiProfile.panel);
      return result is DshUiParsed ? DshUiNodeView(node: result.view.root) : null;
  }
  return null;
}
