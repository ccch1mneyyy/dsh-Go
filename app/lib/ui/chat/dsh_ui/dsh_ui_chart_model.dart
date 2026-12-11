// The `chart` component: its data and its lenient reader. Model cards (live
// ones too) also get scatter / bubble, radar, gauge and heatmap, stacked bars
// and areas, and lines over bars on their own right-hand axis. A plugin view
// keeps the v1 kinds: its SDK schema does not change.

part of 'dsh_ui_model.dart';

enum DshUiChartKind { bar, hbar, line, area, donut, scatter, radar, gauge, heatmap }

/// Limits of the kinds only model cards have.
abstract final class DshUiChartLimits {
  static const scatterPoints = 300;
  static const radarMinAxes = 3;
  static const radarMaxAxes = 12;
  static const radarSeries = 4;

  /// A 7 × 53 contribution calendar fits.
  static const heatCells = 400;
  static const heatColumns = 60;
  static const heatRows = 31;
  static const gaugeBands = 6;
}

/// 图表的一组数据。[values] 与类别一一对应；缺的或不是有限数的位置是 null。
final class DshUiSeries {
  const DshUiSeries({this.name, this.values = const [], this.line = false, this.right = false, this.points = const []});

  final String? name;
  final List<double?> values;

  /// In a bar chart: drawn as a line over the bars.
  final bool line;

  /// Read on the right-hand axis ([DshUiChart.unitRight]).
  final bool right;

  /// A scatter chart's points.
  final List<DshUiPoint> points;
}

/// A point of a scatter chart; a [size] makes it a bubble (sized by area).
final class DshUiPoint {
  const DshUiPoint(this.x, this.y, {this.size, this.label});

  final double x;
  final double y;
  final double? size;
  final String? label;
}

/// A stretch of a gauge's track, from the band before it (or the minimum)
/// up to [to].
final class DshUiGaugeBand {
  const DshUiGaugeBand(this.to, this.tone);

  final double to;
  final DshUiTone tone;
}

final class DshUiGauge {
  const DshUiGauge({required this.value, this.min = 0, this.max = 100, this.target, this.bands = const [], this.label});

  final double value;
  final double min;
  final double max;
  final double? target;

  /// Ascending by [DshUiGaugeBand.to], inside [min]..[max].
  final List<DshUiGaugeBand> bands;
  final String? label;
}

/// A heatmap's grid: one row of [values] per [rows] label, one value per
/// [columns] label; null is an empty cell. Labels may be empty.
final class DshUiHeatmap {
  const DshUiHeatmap({required this.columns, required this.rows, required this.values});

  final List<String> columns;
  final List<String> rows;
  final List<List<double?>> values;
}

/// `chart`：柱状 / 横向柱状 / 折线 / 面积 / 环形；模型卡另有散点（气泡）、
/// 雷达、仪表、热力图。
final class DshUiChart extends DshUiNode {
  const DshUiChart({
    required super.path,
    required this.kind,
    this.categories = const [],
    this.series = const [],
    this.unit,
    this.caption,
    super.truncation,
    this.stacked = false,
    this.unitRight,
    this.xLabel,
    this.yLabel,
    this.xUnit,
    this.trend = false,
    this.min,
    this.max,
    this.gauge,
    this.heatmap,
  });

  final DshUiChartKind kind;
  final List<String> categories;
  final List<DshUiSeries> series;

  /// The y unit (of the left axis when there are two).
  final String? unit;
  final String? caption;

  /// Bars / areas of the left axis stand on each other (a bar chart's lines
  /// do not).
  final bool stacked;
  final String? unitRight;

  /// Scatter axes.
  final String? xLabel;
  final String? yLabel;
  final String? xUnit;

  /// Scatter: a least-squares line per series.
  final bool trend;

  /// Radar: the rings' range; heatmap: the colour scale's.
  final double? min;
  final double? max;
  final DshUiGauge? gauge;
  final DshUiHeatmap? heatmap;

  /// Some point has a size.
  bool get bubble => kind == DshUiChartKind.scatter && series.any((s) => s.points.any((p) => p.size != null));

  /// A right-hand axis is drawn.
  bool get dual => series.any((s) => s.right);
}

/// The kinds a plugin view knows (its SDK schema).
DshUiChartKind? _pluginChartKind(Object? raw) => switch (raw) {
  null || DshUiMissing() || 'bar' || 'column' || 'columns' => DshUiChartKind.bar,
  'hbar' || 'barh' || 'horizontal' || 'horizontalBar' => DshUiChartKind.hbar,
  'line' || 'spline' => DshUiChartKind.line,
  'area' => DshUiChartKind.area,
  'donut' || 'pie' || 'doughnut' || 'ring' => DshUiChartKind.donut,
  _ => null,
};

/// A model card's kinds, and whether the name says stacked.
(DshUiChartKind, bool)? _modelChartKind(Object? raw) => switch (raw) {
  'scatter' || 'bubble' || 'points' => (DshUiChartKind.scatter, false),
  'radar' || 'spider' => (DshUiChartKind.radar, false),
  'gauge' || 'meter' || 'dial' => (DshUiChartKind.gauge, false),
  'heatmap' || 'heat' || 'calendar' || 'matrix' => (DshUiChartKind.heatmap, false),
  'stacked' || 'stackedBar' || 'stackedColumn' => (DshUiChartKind.bar, true),
  'stackedHbar' || 'stackedHorizontal' => (DshUiChartKind.hbar, true),
  'stackedArea' => (DshUiChartKind.area, true),
  'combo' || 'mixed' => (DshUiChartKind.bar, false),
  _ => switch (_pluginChartKind(raw)) {
    final kind? => (kind, false),
    null => null,
  },
};

bool _flag(Object? raw) => raw == true || raw == 'true';

DshUiNode _chart(Map<String, Object?> raw, String path, _Ctx ctx) {
  final rawKind = raw['kind'];
  final model = !ctx.p.plugin;
  DshUiChartKind? kind;
  var stacked = false;
  if (!model) {
    kind = _pluginChartKind(rawKind);
  } else if (_modelChartKind(rawKind) case (final k, final named)) {
    kind = k;
    stacked = named;
  }
  if (kind == null) {
    ctx.note(
      '$path.kind',
      model ? appL10n.viewChartUnknownKind(_show(rawKind)) : appL10n.viewUiUnknownChart(_show(rawKind)),
    );
    kind = DshUiChartKind.bar;
  }
  var unit = _clip(_string(raw['unit'])?.trim(), 12);
  final caption = _clip(_string(raw['caption']), DshUiLimits.label);
  if (kind == DshUiChartKind.scatter) return _scatter(raw, path, ctx, unit: unit, caption: caption);
  if (kind == DshUiChartKind.gauge) return _gauge(raw, path, ctx, unit: unit, caption: caption);
  if (kind == DshUiChartKind.heatmap) return _heatmap(raw, path, ctx, unit: unit, caption: caption);

  final rawCategories = raw['categories'];
  // Too few or too many axes for a radar: the same data reads as bars.
  if (kind == DshUiChartKind.radar &&
      rawCategories is List &&
      rawCategories.isNotEmpty &&
      (rawCategories.length < DshUiChartLimits.radarMinAxes || rawCategories.length > DshUiChartLimits.radarMaxAxes)) {
    ctx.note('$path.categories', appL10n.viewChartRadarAxes(rawCategories.length));
    kind = DshUiChartKind.bar;
  }
  if (ctx.p.plugin && (_isEmpty(rawCategories) || _isEmpty(raw['series']))) {
    return DshUiEmpty(path: path, type: 'chart');
  }
  if (rawCategories is! List || rawCategories.isEmpty) {
    return ctx.broken('$path.categories', appL10n.viewUiExpectedCategories, type: 'chart');
  }
  final notes = <String>[];
  var categories = [for (final c in rawCategories.take(DshUiLimits.points + 1)) _clip(_string(c) ?? '', 40)!];
  if (categories.length > DshUiLimits.points) {
    ctx.note('$path.categories', appL10n.viewUiCategoryLimit(rawCategories.length, DshUiLimits.points));
    categories = categories.sublist(0, DshUiLimits.points);
    notes.add(appL10n.viewUiFirstPoints(DshUiLimits.points));
  }

  // 宽松：series 写成单个对象，或者 values 直接写在 chart 上。
  var rawSeries = raw['series'];
  if (rawSeries is Map) rawSeries = [rawSeries];
  // 宽松：series 直接写成一组数字。
  if (rawSeries is List && rawSeries.isNotEmpty && rawSeries.every((e) => e == null || e is num || e is String)) {
    rawSeries = [
      {'values': rawSeries},
    ];
  }
  if (rawSeries == null && raw['values'] is List) {
    rawSeries = [
      {'values': raw['values']},
    ];
  }
  if (rawSeries is! List || rawSeries.isEmpty) {
    return ctx.broken('$path.series', appL10n.viewUiExpectedSeries('{name?, values}'), type: 'chart');
  }
  final lines = model && kind == DshUiChartKind.bar;
  final twoAxes = model && (kind == DshUiChartKind.bar || kind == DshUiChartKind.line || kind == DshUiChartKind.area);
  final series = <DshUiSeries>[];
  for (var i = 0; i < rawSeries.length; i++) {
    final item = rawSeries[i];
    final at = '$path.series[$i]';
    // 宽松：series 里的一项直接是数字数组。
    final Object? values = item is Map ? item['values'] : item;
    if (values is! List) {
      ctx.note('$at.values', appL10n.viewUiSkippedSeries);
      continue;
    }
    if (values.length != categories.length && values.length != rawCategories.length) {
      ctx.note('$at.values', appL10n.viewUiValuesCategories(values.length, rawCategories.length));
    }
    var bad = 0;
    final parsed = <double?>[
      for (var j = 0; j < categories.length; j++)
        if (j < values.length) _chartValue(values[j], () => bad++) else null,
    ];
    if (bad > 0) ctx.note('$at.values', appL10n.viewUiNonFiniteValues(bad));
    final style = item is Map ? (item['kind'] ?? item['type']) : null;
    final axis = item is Map ? item['axis'] : null;
    series.add(
      DshUiSeries(
        name: item is Map ? _clip(_string(item['name']), 40) : null,
        values: List.unmodifiable(parsed),
        line: lines && (style == 'line' || style == 'spline' || style == 'area'),
        right: twoAxes && (axis == 'right' || axis == 'y2' || axis == 'secondary'),
      ),
    );
  }
  if (series.isEmpty) {
    return ctx.broken('$path.series', appL10n.viewUiNoSeries, type: 'chart');
  }
  var kept = series;
  final limit = kind == DshUiChartKind.radar ? DshUiChartLimits.radarSeries : DshUiLimits.series;
  if (kind == DshUiChartKind.donut && kept.length > 1) {
    ctx.note('$path.series', appL10n.viewUiDonutSeries(kept.length - 1));
    kept = kept.sublist(0, 1);
    notes.add(appL10n.viewUiFirstSeries);
  } else if (kept.length > limit) {
    ctx.note('$path.series', appL10n.viewUiSeriesLimit(kept.length, limit));
    kept = kept.sublist(0, limit);
    notes.add(appL10n.viewUiFirstSeriesCount(limit));
  }
  if (kept.every((s) => s.values.every((v) => v == null))) {
    if (ctx.p.plugin) return DshUiEmpty(path: path, type: 'chart');
    return ctx.broken('$path.series', appL10n.viewUiNoFiniteValues, type: 'chart');
  }
  final rightUnit = _clip(_string(raw['unitRight'] ?? raw['rightUnit'])?.trim(), 12);
  // Everything on the right is just one axis, on the left (with its unit).
  if (kept.every((s) => s.right)) {
    kept = [for (final s in kept) DshUiSeries(name: s.name, values: s.values, line: s.line)];
    if (rightUnit != null && rightUnit.isNotEmpty) unit = rightUnit;
  }
  if (model && !stacked) stacked = _flag(raw['stacked']);
  if (stacked) {
    if (kind != DshUiChartKind.bar && kind != DshUiChartKind.hbar && kind != DshUiChartKind.area) {
      ctx.note('$path.stacked', appL10n.viewChartStackedKinds);
      stacked = false;
    } else if (kept.where((s) => !s.right && !s.line).length < 2) {
      stacked = false;
    }
  }
  final dual = kept.any((s) => s.right);
  return DshUiChart(
    path: path,
    kind: kind,
    categories: List.unmodifiable(categories),
    series: List.unmodifiable(kept),
    unit: unit,
    caption: caption,
    stacked: stacked,
    unitRight: dual ? rightUnit : null,
    min: kind == DshUiChartKind.radar ? _number(raw['min'], '$path.min', ctx) : null,
    max: kind == DshUiChartKind.radar ? _number(raw['max'], '$path.max', ctx) : null,
    truncation: notes.isEmpty ? null : appL10n.viewUiTruncated(notes.join(appL10n.viewListSeparator)),
  );
}

/// 图表值：有限数；数字字符串里的千分位逗号和末尾的 % 也认。
double? _chartValue(Object? value, void Function() onBad) {
  if (value is DshUiMissing) return null;
  if (value is num) {
    if (value.isFinite) return value.toDouble();
    onBad();
    return null;
  }
  if (value is String) {
    var s = value.trim().replaceAll(',', '').replaceAll('_', '');
    if (s.endsWith('%')) s = s.substring(0, s.length - 1).trim();
    final parsed = double.tryParse(s);
    if (parsed != null && parsed.isFinite) return parsed;
  }
  if (value != null) onBad();
  return null;
}

// ── scatter ──────────────────────────────────────────

bool _looksLikePoint(Object? p) =>
    (p is List && p.length >= 2 && p.length <= 4 && p[0] is! List) ||
    (p is Map && p.containsKey('x') && p.containsKey('y'));

DshUiNode _scatter(Map<String, Object?> raw, String path, _Ctx ctx, {String? unit, String? caption}) {
  var rawSeries = raw['series'];
  if (rawSeries is Map) rawSeries = [rawSeries];
  if (rawSeries == null && raw['points'] is List) rawSeries = [raw['points']];
  // 宽松：series 直接写成一串点。
  if (rawSeries is List && rawSeries.isNotEmpty && rawSeries.every(_looksLikePoint)) rawSeries = [rawSeries];
  if (rawSeries is! List || rawSeries.isEmpty) {
    return ctx.broken('$path.series', appL10n.viewUiExpectedSeries('{name?, points: [[x, y]]}'), type: 'chart');
  }
  final notes = <String>[];
  final series = <DshUiSeries>[];
  var budget = DshUiChartLimits.scatterPoints;
  var total = 0;
  for (var i = 0; i < rawSeries.length; i++) {
    final item = rawSeries[i];
    final at = '$path.series[$i]';
    if (series.length >= DshUiLimits.series) {
      ctx.note('$path.series', appL10n.viewUiSeriesLimit(rawSeries.length, DshUiLimits.series));
      notes.add(appL10n.viewUiFirstSeriesCount(DshUiLimits.series));
      break;
    }
    final Object? points = item is Map ? (item['points'] ?? item['data'] ?? item['values']) : item;
    if (points is! List) {
      ctx.note('$at.points', appL10n.viewChartSkippedPoints);
      continue;
    }
    var bad = 0;
    final parsed = <DshUiPoint>[];
    for (final p in points) {
      total++;
      if (budget == 0) continue;
      final point = _scatterPoint(p);
      if (point == null) {
        bad++;
        continue;
      }
      parsed.add(point);
      budget--;
    }
    if (bad > 0) ctx.note('$at.points', appL10n.viewChartBadPoints(bad));
    series.add(
      DshUiSeries(name: item is Map ? _clip(_string(item['name']), 40) : null, points: List.unmodifiable(parsed)),
    );
  }
  if (total > DshUiChartLimits.scatterPoints) {
    ctx.note('$path.series', appL10n.viewChartPointLimit(total, DshUiChartLimits.scatterPoints));
    notes.add(appL10n.viewUiFirstPoints(DshUiChartLimits.scatterPoints));
  }
  if (series.every((s) => s.points.isEmpty)) {
    return ctx.broken('$path.series', appL10n.viewUiNoFiniteValues, type: 'chart');
  }
  return DshUiChart(
    path: path,
    kind: DshUiChartKind.scatter,
    series: List.unmodifiable(series),
    unit: unit,
    caption: caption,
    xUnit: _clip(_string(raw['xUnit'])?.trim(), 12),
    xLabel: _clip(_string(raw['xLabel']), 40),
    yLabel: _clip(_string(raw['yLabel']), 40),
    trend: _flag(raw['trend']),
    truncation: notes.isEmpty ? null : appL10n.viewUiTruncated(notes.join(appL10n.viewListSeparator)),
  );
}

/// `[x, y]`, `[x, y, size]`, `[x, y, size, label]` or `{x, y, size?, label?}`.
DshUiPoint? _scatterPoint(Object? p) {
  Object? x;
  Object? y;
  Object? size;
  Object? label;
  if (p is List && p.length >= 2) {
    x = p[0];
    y = p[1];
    if (p.length > 2) size = p[2];
    if (p.length > 3) label = p[3];
  } else if (p is Map) {
    x = p['x'];
    y = p['y'];
    size = p['size'] ?? p['r'] ?? p['z'];
    label = p['label'] ?? p['name'];
  } else {
    return null;
  }
  void ignore() {}
  final px = _chartValue(x, ignore);
  final py = _chartValue(y, ignore);
  if (px == null || py == null) return null;
  final s = _chartValue(size, ignore);
  return DshUiPoint(px, py, size: s != null && s > 0 ? s : null, label: _clip(_string(label), 40));
}

// ── gauge ────────────────────────────────────────────

DshUiNode _gauge(Map<String, Object?> raw, String path, _Ctx ctx, {String? unit, String? caption}) {
  final values = raw['values'];
  final value = _chartValue(raw['value'] ?? (values is List && values.isNotEmpty ? values.first : null), () {});
  if (value == null) return ctx.broken('$path.value', appL10n.viewUiExpectedFinite, type: 'chart');
  var min = _number(raw['min'], '$path.min', ctx) ?? 0;
  final givenMax = _number(raw['max'], '$path.max', ctx);
  var max = givenMax ?? (value > 100 && min < value ? _niceCeil(value) : 100);
  // No max, a min at or past 100: the arc still starts at that min.
  if (givenMax == null && max <= min) max = min + math.max(min.abs(), 1);
  if (max <= min) {
    (min, max) = max < min ? (max, min) : (min, min + math.max(min.abs(), 1));
    ctx.note('$path.max', appL10n.viewChartGaugeRange(formatDshUiNumber(min), formatDshUiNumber(max)));
  }
  final bands = <DshUiGaugeBand>[];
  final rawBands = raw['bands'] ?? raw['ranges'];
  if (rawBands is List) {
    var bad = 0;
    for (final b in rawBands) {
      final to = b is Map ? _chartValue(b['to'] ?? b['max'], () {}) : null;
      final tone = b is Map ? _bandTone(b['tone'] ?? b['color']) : null;
      if (to == null || tone == null) {
        bad++;
      } else {
        bands.add(DshUiGaugeBand(to.clamp(min, max).toDouble(), tone));
      }
    }
    bands.sort((a, b) => a.to.compareTo(b.to));
    // A band that ends where the one before it did has no length.
    for (var i = bands.length - 1; i > 0; i--) {
      if (bands[i].to <= bands[i - 1].to) bands.removeAt(i);
    }
    if (bands.isNotEmpty && bands.first.to <= min) bands.removeAt(0);
    if (bands.length > DshUiChartLimits.gaugeBands) bands.removeRange(DshUiChartLimits.gaugeBands, bands.length);
    if (bad > 0) ctx.note('$path.bands', appL10n.viewChartBadBands(bad));
  } else if (rawBands != null && rawBands is! DshUiMissing) {
    ctx.note('$path.bands', appL10n.viewChartBadBands(1));
  }
  return DshUiChart(
    path: path,
    kind: DshUiChartKind.gauge,
    unit: unit,
    caption: caption,
    gauge: DshUiGauge(
      value: value,
      min: min,
      max: max,
      target: _number(raw['target'] ?? raw['goal'], '$path.target', ctx),
      bands: List.unmodifiable(bands),
      label: _clip(_string(raw['label'] ?? raw['name']), 40),
    ),
  );
}

DshUiTone? _bandTone(Object? raw) => switch (raw) {
  'good' || 'success' || 'positive' || 'green' => DshUiTone.good,
  'warn' || 'warning' || 'caution' || 'yellow' || 'orange' => DshUiTone.warn,
  'bad' || 'danger' || 'error' || 'negative' || 'red' => DshUiTone.bad,
  'info' || 'neutral' || 'blue' => DshUiTone.info,
  _ => null,
};

/// The smallest 1, 2, 2.5 or 5 × 10ⁿ at or above [value] (> 0).
double _niceCeil(double value) {
  final magnitude = math.pow(10, (math.log(value) / math.ln10).floor()).toDouble();
  for (final step in const [1.0, 2.0, 2.5, 5.0, 10.0]) {
    if (step * magnitude >= value) return step * magnitude;
  }
  return 10 * magnitude;
}

// ── heatmap ──────────────────────────────────────────

DshUiNode _heatmap(Map<String, Object?> raw, String path, _Ctx ctx, {String? unit, String? caption}) {
  final rawValues = raw['values'] ?? raw['data'] ?? raw['matrix'];
  final rawColumns = raw['x'] ?? raw['columns'] ?? raw['categories'];
  final rawRows = raw['y'] ?? raw['rows'];
  final columnLabels = rawColumns is List ? rawColumns : const [];
  final rowLabels = rawRows is List ? rawRows : const [];
  if (rawValues is! List || rawValues.isEmpty) {
    return ctx.broken('$path.values', appL10n.viewChartExpectedMatrix, type: 'chart');
  }
  final List<List<Object?>> grid;
  if (rawValues.every((r) => r is List)) {
    grid = [for (final r in rawValues) r as List];
  } else if (columnLabels.isNotEmpty) {
    // 宽松：一维数组按列数折成行。
    final n = columnLabels.length;
    grid = [for (var i = 0; i < rawValues.length; i += n) rawValues.sublist(i, math.min(i + n, rawValues.length))];
  } else {
    grid = [rawValues];
  }
  final columnCount = math.max(columnLabels.length, grid.fold<int>(0, (w, r) => math.max(w, r.length)));
  if (columnCount == 0) return ctx.broken('$path.values', appL10n.viewChartExpectedMatrix, type: 'chart');
  final rowCount = math.max(rowLabels.length, grid.length);
  final columns = math.min(columnCount, DshUiChartLimits.heatColumns);
  final rows = math.min(rowCount, math.min(DshUiChartLimits.heatRows, DshUiChartLimits.heatCells ~/ columns));
  final notes = <String>[];
  if (columns < columnCount || rows < rowCount) {
    ctx.note(
      '$path.values',
      appL10n.viewChartHeatLimit(
        DshUiChartLimits.heatCells,
        DshUiChartLimits.heatRows,
        DshUiChartLimits.heatColumns,
        rows,
        columns,
      ),
    );
    notes.add(appL10n.viewChartFirstCells(rows, columns));
  }
  var bad = 0;
  final values = [
    for (var r = 0; r < rows; r++)
      List<double?>.unmodifiable([
        for (var c = 0; c < columns; c++)
          r < grid.length && c < grid[r].length ? _chartValue(grid[r][c], () => bad++) : null,
      ]),
  ];
  if (bad > 0) ctx.note('$path.values', appL10n.viewUiNonFiniteValues(bad));
  if (values.every((row) => row.every((v) => v == null))) {
    return ctx.broken('$path.values', appL10n.viewUiNoFiniteValues, type: 'chart');
  }
  String label(List<Object?> labels, int i) => i < labels.length ? _clip(_string(labels[i]) ?? '', 24)! : '';
  return DshUiChart(
    path: path,
    kind: DshUiChartKind.heatmap,
    unit: unit,
    caption: caption,
    min: _number(raw['min'], '$path.min', ctx),
    max: _number(raw['max'], '$path.max', ctx),
    heatmap: DshUiHeatmap(
      columns: List.unmodifiable([for (var c = 0; c < columns; c++) label(columnLabels, c)]),
      rows: List.unmodifiable([for (var r = 0; r < rows; r++) label(rowLabels, r)]),
      values: List.unmodifiable(values),
    ),
    truncation: notes.isEmpty ? null : appL10n.viewUiTruncated(notes.join(appL10n.viewListSeparator)),
  );
}

// ── summary ──────────────────────────────────────────

String _withUnit(double? v, String? unit) {
  if (v == null) return '—';
  final n = formatDshUiNumber(v);
  if (unit == null || unit.isEmpty) return n;
  return unit == '%' ? '$n%' : '$n $unit';
}

/// The chart's line of [dshUiSummary].
String _chartSummary(DshUiChart chart) => appL10n.viewUiSummaryChart(switch (chart) {
  DshUiChart(gauge: final g?) =>
    g.label == null ? _withUnit(g.value, chart.unit) : '${g.label}=${_withUnit(g.value, chart.unit)}',
  DshUiChart(heatmap: final h?) => _heatSummary(h, chart.unit),
  DshUiChart(kind: DshUiChartKind.scatter, :final series) => appL10n.viewChartSummaryPoints(
    chart.bubble ? appL10n.viewChartBubble : appL10n.viewChartScatter,
    series.fold<int>(0, (n, s) => n + s.points.length),
  ),
  DshUiChart(:final categories, :final series, :final unit) => [
    for (var i = 0; i < categories.length; i++)
      '${categories[i]}=${_withUnit(series.first.values[i], series.first.right ? chart.unitRight : unit)}',
  ].join(', '),
});

String _heatSummary(DshUiHeatmap h, String? unit) {
  (int, int)? top;
  for (var r = 0; r < h.rows.length; r++) {
    for (var c = 0; c < h.columns.length; c++) {
      final v = h.values[r][c];
      if (v != null && (top == null || v > h.values[top.$1][top.$2]!)) top = (r, c);
    }
  }
  final (r, c) = top!;
  final where = [h.rows[r], h.columns[c]].where((s) => s.isNotEmpty).join(' ');
  return appL10n.viewChartSummaryHeat(
    h.rows.length,
    h.columns.length,
    where.isEmpty ? '${r + 1},${c + 1}' : where,
    _withUnit(h.values[r][c], unit),
  );
}
