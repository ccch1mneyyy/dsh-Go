// 「复制数据」 for a chart or table in a dsh-ui card: its numbers as CSV, ready
// to paste into a spreadsheet.

import '../../../l10n/l10n.dart';
import 'dsh_ui_model.dart';

/// The data behind [node] as CSV, one line per row (a field with a comma,
/// quote or line break goes in double quotes), or null when it has no grid
/// of data to give: a plot, a gauge, the kinds drawn from records of their
/// own.
///
/// A table: its header row, then its rows. A category chart: one column of
/// categories, then a column per series under its name. A heatmap: its
/// grid, row labels down the side. Numbers are written in full, without
/// the grouping and rounding the card shows.
String? dshUiCsv(DshUiNode node) {
  final List<List<String>>? rows = switch (node) {
    DshUiTable(:final columns, :final rows) => [
      [for (final c in columns) c.label],
      ...rows,
    ],
    DshUiChart(:final heatmap?) => [
      ['', ...heatmap.columns],
      for (final (i, label) in heatmap.rows.indexed) [label, for (final v in heatmap.values[i]) _number(v)],
    ],
    DshUiChart(:final categories, :final series) when categories.isNotEmpty && series.any((s) => s.values.isNotEmpty) =>
      [
        ['', for (final (i, s) in series.indexed) s.name ?? appL10n.viewChartSeries(i + 1)],
        for (final (i, category) in categories.indexed) [category, for (final s in series) _number(s.values[i])],
      ],
    _ => null,
  };
  return rows?.map((row) => row.map(_field).join(',')).join('\n');
}

String _number(double? value) => switch (value) {
  null => '',
  // 3800, not 3800.0.
  final v when v == v.truncateToDouble() && v.abs() < 1e15 => v.toInt().toString(),
  final v => v.toString(),
};

final _needsQuotes = RegExp(r'[",\r\n]');

String _field(String text) => _needsQuotes.hasMatch(text) ? '"${text.replaceAll('"', '""')}"' : text;
