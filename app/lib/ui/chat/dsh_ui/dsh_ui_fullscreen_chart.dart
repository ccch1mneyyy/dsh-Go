// A `chart` full screen: drawn to fill the page. A bar, line or area chart
// with more categories than fit comfortably scrolls sideways at a slot width
// two fingers can pinch wider or narrower; one finger scrolls (the chart's
// own sliding readout gives way), a tap reads the category. Horizontal bars
// get taller rows, up to a point, then scroll.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../../l10n/l10n.dart';
import '../../theme/theme.dart';
import 'dsh_ui_chart.dart';
import 'dsh_ui_model.dart';
import 'dsh_ui_style.dart';

/// More categories than this scroll sideways instead of squeezing.
const dshUiChartFitCategories = 12;

class DshUiChartFull extends StatelessWidget {
  const DshUiChartFull({super.key, required this.node});

  final DshUiChart node;

  /// Horizontal bars: a row never grows past this.
  static const _hbarRow = 56.0;

  @override
  Widget build(BuildContext context) {
    final node = this.node;
    final caption = node.caption;
    return LayoutBuilder(
      builder: (context, box) {
        final Widget body = switch (node.kind) {
          DshUiChartKind.bar ||
          DshUiChartKind.line ||
          DshUiChartKind.area when node.categories.length > dshUiChartFitCategories => _WideChart(node: node),
          DshUiChartKind.hbar => _hbar(node, box.maxHeight),
          _ => _Fill(
            builder: (height) => DshUiChartView(chart: node, height: height),
          ),
        };
        if (caption == null) return body;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: body),
            const SizedBox(height: 12),
            Text(
              caption,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          ],
        );
      },
    );
  }

  Widget _hbar(DshUiChart node, double available) {
    final n = node.categories.length;
    // The card's own row height, roomier while they still fit.
    final natural = math.max(DshUiMetrics.hbarRow, (node.stacked ? 1 : node.series.length) * 10.0 + 14);
    final row = (available * 0.85 / n).clamp(natural, math.max(natural, _hbarRow)).toDouble();
    return SingleChildScrollView(
      child: DshUiChartView(chart: node, height: row * n),
    );
  }
}

/// Gives [builder] the height that makes all it builds (the drawing plus
/// the key and axis titles round it) fill the height it is given: what goes
/// round the drawing is measured after a layout and taken off. Two
/// corrections at a size at most, so a drawing that keeps a size of its own
/// cannot make it hunt.
class _Fill extends StatefulWidget {
  const _Fill({required this.builder});

  final Widget Function(double height) builder;

  @override
  State<_Fill> createState() => _FillState();
}

class _FillState extends State<_Fill> {
  static const _least = 120.0;

  double _around = 0;
  double _asked = 0;
  int _corrections = 0;
  Size? _box;

  void _measured(Size size) {
    if (!mounted || _corrections >= 2) return;
    final around = size.height - _asked;
    if ((around - _around).abs() <= 0.5) return;
    setState(() {
      _corrections++;
      _around = math.max(0, around);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (box.biggest != _box) {
          _box = box.biggest;
          _corrections = 0;
        }
        final height = _asked = math.max(_least, box.maxHeight - _around);
        // Until measured it may run over by the key's height: clipped, not an
        // overflow, and corrected before the page has faded in.
        return ClipRect(
          child: OverflowBox(
            alignment: Alignment.topCenter,
            maxHeight: double.infinity,
            child: _Measured(onSize: _measured, child: widget.builder(height)),
          ),
        );
      },
    );
  }
}

class _Measured extends SingleChildRenderObjectWidget {
  const _Measured({required this.onSize, super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasured(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasured renderObject) => renderObject.onSize = onSize;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onSize);

  ValueChanged<Size> onSize;
  Size? _reported;

  @override
  void performLayout() {
    super.performLayout();
    if (size == _reported) return;
    final measured = _reported = size;
    SchedulerBinding.instance.addPostFrameCallback((_) => onSize(measured));
  }
}

/// A category chart too long for the page: as wide as its slots, scrolled
/// with one finger, the slots pinched with two.
class _WideChart extends StatefulWidget {
  const _WideChart({required this.node});

  final DshUiChart node;

  @override
  State<_WideChart> createState() => _WideChartState();
}

class _WideChartState extends State<_WideChart> {
  static const _maxSlot = 96.0;

  final _scroll = ScrollController();

  /// Width of one category; null until pinched (then [_initialSlot]).
  double? _slot;
  bool _pinching = false;
  bool _used = false;

  double _pinchSlot = 0;
  double _pinchSpan = 1;

  /// The category (fractional) under the fingers when the pinch began.
  double _anchor = 0;

  double _viewport = 0;

  int get _count => widget.node.categories.length;

  /// Fits the page when that leaves room for a bar of every series (or a
  /// dot); otherwise that room, scrolled.
  double get _initialSlot {
    final node = widget.node;
    final room = node.kind == DshUiChartKind.bar && !node.stacked
        ? math.max(24.0, node.series.length * 8.0 + 12)
        : 24.0;
    return math.max(_viewport / _count, room);
  }

  double _clampSlot(double slot) => slot.clamp(_viewport / _count, math.max(_viewport / _count, _maxSlot)).toDouble();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scrolled() {
    if (!_used && _scroll.offset > 4) setState(() => _used = true);
  }

  double _local(double globalX) {
    final box = context.findRenderObject()! as RenderBox;
    return box.globalToLocal(Offset(globalX, 0)).dx;
  }

  void _pinchStart(double span, double focal) {
    final slot = _clampSlot(_slot ?? _initialSlot);
    setState(() {
      _pinching = true;
      _used = true;
    });
    _pinchSlot = slot;
    _pinchSpan = math.max(span, 24);
    _anchor = (_scroll.offset + _local(focal)) / slot;
  }

  void _pinchUpdate(double span, double focal) {
    final slot = _clampSlot(_pinchSlot * math.max(span, 24) / _pinchSpan);
    final width = math.max(_viewport, _count * slot);
    final offset = (_anchor * slot - _local(focal)).clamp(0.0, math.max(0.0, width - _viewport)).toDouble();
    // Ahead of the layout that widens the content: the new offset lies
    // inside the new extent, which is in place before the frame is painted.
    _scroll.jumpTo(offset);
    setState(() => _slot = slot);
  }

  void _pinchEnd() => setState(() => _pinching = false);

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              _viewport = box.maxWidth;
              final slot = _clampSlot(_slot ?? _initialSlot);
              final width = math.max(_viewport, _count * slot);
              return RawGestureDetector(
                gestures: {
                  _PinchRecognizer: GestureRecognizerFactoryWithHandlers<_PinchRecognizer>(
                    _PinchRecognizer.new,
                    (r) => r
                      ..onStart = _pinchStart
                      ..onUpdate = _pinchUpdate
                      ..onEnd = _pinchEnd,
                  ),
                },
                child: Scrollbar(
                  controller: _scroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    physics: _pinching ? const NeverScrollableScrollPhysics() : null,
                    // One finger sideways scrolls: the chart's sliding readout
                    // never gets far enough to claim the drag, so the scroll
                    // view does; a tap still reaches the chart.
                    child: MediaQuery(
                      data: media.copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: double.infinity)),
                      child: SizedBox(
                        width: width,
                        child: _Fill(
                          builder: (height) => DshUiChartView(chart: widget.node, height: height),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        AnimatedOpacity(
          opacity: _used ? 0 : 1,
          duration: AppMotion.of(context, AppMotion.quick),
          child: Text(
            context.l10n.viewFullChartHint,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary, fontSize: 12),
          ),
        ),
      ],
    );
  }
}

/// Two fingers down: takes both pointers at once (before either has moved
/// far enough to scroll or read the chart) and reports their sideways span
/// and midpoint. One finger never wins it.
class _PinchRecognizer extends OneSequenceGestureRecognizer {
  void Function(double span, double focal)? onStart;
  void Function(double span, double focal)? onUpdate;
  VoidCallback? onEnd;

  final _at = <int, Offset>{};

  /// Claimed both pointers.
  bool _won = false;

  /// Reporting (two fingers on it).
  bool _active = false;

  double get _span {
    final [a, b, ...] = _at.values.toList();
    return (a.dx - b.dx).abs();
  }

  double get _focal {
    final [a, b, ...] = _at.values.toList();
    return (a.dx + b.dx) / 2;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _at[event.pointer] = event.position;
    if (_at.length >= 2 && !_won) {
      _won = true;
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (_active || _at.length < 2) return;
    _active = true;
    onStart?.call(_span, _focal);
  }

  @override
  void rejectGesture(int pointer) {
    _at.remove(pointer);
    stopTrackingPointer(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _at[event.pointer] = event.position;
      if (_active && _at.length >= 2) onUpdate?.call(_span, _focal);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _at.remove(event.pointer);
      if (_active && _at.length < 2) {
        _active = false;
        onEnd?.call();
      }
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    if (!_won) resolve(GestureDisposition.rejected);
    _won = false;
    _at.clear();
  }

  @override
  String get debugDescription => 'pinch';
}
