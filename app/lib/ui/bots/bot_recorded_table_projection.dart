/// The static subset of a recorded Deep View table. A native table may draw
/// this only when its normalized text survives conversion without data loss.
final class RecordedTableProjection {
  const RecordedTableProjection._(this.labels, this.rows);

  final List<String> labels;
  final List<List<String>> rows;

  static RecordedTableProjection? fromJson(Map<String, Object?> raw, {required int maxColumns, required int maxRows}) {
    // A legacy text caption is still static; an expression is not.
    final caption = raw['caption'];
    if (caption != null && caption is! String) return null;
    final columns = raw['columns'], rawRows = raw['rows'];
    if (columns is! List ||
        rawRows is! List ||
        columns.isEmpty ||
        columns.length > maxColumns ||
        rawRows.length > maxRows) {
      return null;
    }
    final labels = <String>[];
    for (final col in columns) {
      final label = col is Map ? col['label'] ?? col['key'] : col;
      if (label is! String || (col is Map && col.containsKey('format'))) return null;
      labels.add(label);
    }
    final rows = <List<String>>[];
    for (final rawRow in rawRows) {
      if (rawRow is! List || rawRow.length != labels.length) return null;
      final row = <String>[];
      for (final cell in rawRow) {
        final shown = switch (cell) {
          null => '',
          final String s => s,
          final num n when n.isFinite => n.toString(),
          final bool b => b.toString(),
          _ => null,
        };
        if (shown == null) return null;
        row.add(shown);
      }
      rows.add(row);
    }
    return RecordedTableProjection._(labels, rows);
  }

  /// Detect native clipping, trimming or structural loss without duplicating
  /// the shared parser's per-cell length limits.
  bool matches(List<String> actualLabels, List<List<String>> actualRows) {
    bool same(List<String> a, List<String> b) =>
        a.length == b.length && Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
    return same(labels, actualLabels) &&
        rows.length == actualRows.length &&
        Iterable<int>.generate(rows.length).every((i) => same(rows[i], actualRows[i]));
  }
}
