// DS Bot's recorded show_view is never an interactive tool request.
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../chat/dsh_ui/dsh_ui_model.dart';
import '../chat/dsh_ui/dsh_ui_widgets.dart' show DshUiNodeView;
import '../chat/output_page.dart';
import '../chat/widgets/chat_card.dart';
import '../theme/app_icons.dart';
import 'bot_recorded_table_projection.dart';
import 'install_card.dart' show dsBotWebOpenerProvider;

class BotRecordedViewCard extends StatelessWidget {
  const BotRecordedViewCard({super.key, required this.record});
  final DsBotRecordedView record;

  @override
  Widget build(BuildContext context) {
    final content = _recorded(record.view, 0, [0]);
    return ChatCard(
      icon: AppIcons.panel,
      title: record.title.isEmpty ? context.l10n.botsViewDetails : record.title,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
          child: content ?? const _OpenInWeb(),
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
      final table = RecordedTableProjection.fromJson(
        raw,
        maxColumns: DshUiProfile.tableColumns,
        maxRows: DshUiProfile.tableRows,
      );
      if (table == null) return null;
      final result = dshUiFromJson({
        'type': 'table',
        'columns': table.labels,
        'rows': table.rows,
      }, profile: DshUiProfile.panel);
      final root = result is DshUiParsed ? result.view.root : null;
      final caption = raw['caption'] as String?;
      final hasCaption = caption != null && caption.isNotEmpty;
      if (!hasCaption &&
          root is DshUiTable &&
          root.truncation == null &&
          table.matches(root.columns.map((column) => column.label).toList(), root.rows)) {
        return DshUiNodeView(node: root);
      }
      // Empty tables also lose their headers in the compact renderer.
      final empty = root is DshUiEmpty && table.rows.isEmpty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (root is DshUiEmpty) DshUiNodeView(node: root),
          Wrap(
            spacing: 8,
            children: [
              Builder(
                builder: (context) => OutlinedButton(
                  onPressed: () => Navigator.of(context).push(
                    OutputPage.route(
                      title: context.l10n.viewFullTable,
                      // Only encode on demand. Show scalar values as data, not
                      // markdown or instructions; preserve e.g. null vs "".
                      text: const JsonEncoder.withIndent('  ')
                          .convert({'columns': table.labels, 'rows': raw['rows'], if (hasCaption) 'caption': caption}),
                    ),
                  ),
                  child: Text(context.l10n.botsFullText),
                ),
              ),
              if (!empty || hasCaption) const _OpenInWeb(),
            ],
          ),
        ],
      );
  }
  return null;
}

class _OpenInWeb extends ConsumerWidget {
  const _OpenInWeb();

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    onPressed: () => ref.read(dsBotWebOpenerProvider)(context, ref),
    child: Text(context.l10n.commonOpenInWeb),
  );
}
