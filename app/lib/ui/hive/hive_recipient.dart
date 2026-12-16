// Whom the next words are for, picked on a dial: the room's members key at the top right,
// held, opens a quarter circle out of the corner; the finger slides along it, whoever is
// under it rises and grows, the name stands inside the curve, a tick in the hand; lifting
// the finger picks. A plain tap on the key stays what it was (the members). Held and let go
// without sliding, the dial stays open to be tapped.
//
// ```
//                      (✳ ◉ ◌)   the key
//               ◌  ·  ·
//            ✳   Codex   ·
//           (◉)           ·      under the finger it grows
//            ◌
// ```

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../common/progressive_blur.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_map.dart' show HiveTint;

/// One who can be spoken to; [id] null is everybody.
typedef HiveRecipient = ({String? id, String agent, String name});

class HiveDial extends StatefulWidget {
  const HiveDial({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    required this.child,
    this.onTap,
    this.semanticLabel,
  });

  /// Everybody first, then each member.
  final List<HiveRecipient> options;
  final String? selected;
  final ValueChanged<String?> onChanged;

  /// A plain tap on the key.
  final VoidCallback? onTap;
  final String? semanticLabel;
  final Widget child;

  @override
  State<HiveDial> createState() => _HiveDialState();
}

class _HiveDialState extends State<HiveDial> with SingleTickerProviderStateMixin {
  static const _item = 46.0;

  /// The band the faces sit on, half its width.
  static const _band = 31.0;

  /// From the line to the left of the key round to the line under it, a little short of both.
  static const _from = 6 * math.pi / 180, _to = 84 * math.pi / 180;

  /// How long a press is a tap; after it the finger is choosing.
  static const _hold = Duration(milliseconds: 180);

  final _portal = OverlayPortalController();
  late final _open = AnimationController(vsync: this, duration: AppMotion.emphasized, reverseDuration: AppMotion.quick);

  /// The finger's angle on the dial while it is on it; null off it.
  final _finger = ValueNotifier<double?>(null);
  Timer? _holding;
  Offset? _downAt;
  bool _down = false;
  bool _sliding = false;
  bool _moved = false;
  int? _over;

  @override
  void dispose() {
    _holding?.cancel();
    _open.dispose();
    _finger.dispose();
    super.dispose();
  }

  int get _count => widget.options.length;

  /// Wide enough that neighbours do not touch.
  double get _radius => math.max(116, _count * (_item + 6) / (_to - _from));

  double _angleOf(int index) => _count == 1 ? (_from + _to) / 2 : _from + (_to - _from) * index / (_count - 1);

  Offset _centre() {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  void _show() {
    if (_portal.isShowing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _portal.show();
    _open.forward(from: 0);
  }

  Future<void> _hide() async {
    _finger.value = null;
    _over = null;
    _sliding = false;
    if (!_portal.isShowing) return;
    await _open.reverse();
    if (mounted && _open.isDismissed) _portal.hide();
  }

  void _pick(int index) {
    final id = widget.options[index].id;
    if (id != widget.selected) {
      Feel.tap();
      widget.onChanged(id);
    }
    unawaited(_hide());
  }

  void _slide(Offset at) {
    final off = at - _centre(), far = off.distance, radius = _radius;
    // 0 to the left of the key, a quarter turn straight under it.
    final angle = math.atan2(off.dy, -off.dx);
    final on = far > radius * 0.42 && far < radius + 96 && angle > _from - 0.35 && angle < _to + 0.35;
    int? over;
    if (on) {
      over = _count == 1 ? 0 : ((angle - _from) / (_to - _from) * (_count - 1)).round().clamp(0, _count - 1);
    }
    _finger.value = on ? angle.clamp(_from, _to) : null;
    if (over != _over) {
      _over = over;
      if (over != null) Feel.tick();
    }
  }

  void _pointerDown(PointerDownEvent event) {
    setState(() => _down = true);
    _downAt = event.position;
    _moved = false;
    _holding?.cancel();
    if (_portal.isShowing) {
      _sliding = true;
      return _slide(event.position);
    }
    _holding = Timer(_hold, () {
      _holding = null;
      if (!mounted || !_down) return;
      Feel.press();
      _show();
      _sliding = true;
    });
  }

  void _pointerMove(PointerMoveEvent event) {
    if ((event.position - (_downAt ?? event.position)).distance > 10) _moved = true;
    if (_sliding && _moved) _slide(event.position);
  }

  void _pointerUp(PointerUpEvent event) {
    setState(() => _down = false);
    if (_holding != null) {
      _holding!.cancel();
      _holding = null;
      if (!_moved) widget.onTap?.call();
      return;
    }
    if (!_sliding) return;
    _sliding = false;
    // Held and let go where it was: the dial stays, to be tapped.
    if (!_moved) return;
    final over = _over;
    over == null ? unawaited(_hide()) : _pick(over);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.semanticLabel,
    onTap: widget.onTap,
    onLongPress: _show,
    child: OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _dial,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerUp,
        onPointerCancel: (_) {
          _holding?.cancel();
          _holding = null;
          setState(() => _down = false);
          unawaited(_hide());
        },
        child: AnimatedScale(
          scale: _down ? 0.94 : 1,
          duration: AppMotion.of(context, AppMotion.press),
          curve: AppMotion.std,
          // The key's own tap is taken here: a press may turn into a slide.
          child: IgnorePointer(child: widget.child),
        ),
      ),
    ),
  );

  Widget _dial(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, tint = HiveTint.of(context);
    final centre = _centre(), radius = _radius, size = MediaQuery.sizeOf(context);
    final fill = tint.dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest;
    // Real glass where the theme blurs; the plain surface where it does not.
    final glass = DshSurfaces.of(context).blurEnabled && !(MediaQuery.maybeHighContrastOf(context) ?? false);
    final grow = CurvedAnimation(parent: _open, curve: AppMotion.glide, reverseCurve: AppMotion.exit);
    Offset at(double angle, double far) => centre + Offset(-math.cos(angle), math.sin(angle)) * far;
    return Stack(
      children: [
        // The page steps back where the dial is: blurred and dimmed out of the corner, clear again
        // further off. A tap on it puts the dial away.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_hide()),
            child: AnimatedBuilder(
              animation: grow,
              builder: (context, _) => Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: centre.dy + radius + 150,
                    child: ProgressiveBlur(
                      direction: AxisDirection.up,
                      height: centre.dy + radius + 150,
                      maxSigma: 12,
                      intensity: grow.value.clamp(0.0, 1.0),
                    ),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: Alignment(centre.dx / size.width * 2 - 1, centre.dy / size.height * 2 - 1),
                          radius: (radius + 230) / size.shortestSide,
                          colors: [
                            Colors.black.withValues(alpha: (tint.dark ? 0.5 : 0.24) * grow.value.clamp(0.0, 1.0)),
                            Colors.black.withValues(alpha: (tint.dark ? 0.26 : 0.1) * grow.value.clamp(0.0, 1.0)),
                            Colors.black.withValues(alpha: 0),
                          ],
                          stops: const [0, 0.6, 1],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // The band: its shadow, then glass over the blurred page, then its rim and the light
        // that follows the finger.
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: Listenable.merge([grow, _finger]),
              builder: (context, _) {
                _DialPainter layer(_DialLayer which) => _DialPainter(
                  layer: which,
                  centre: centre,
                  radius: radius,
                  band: _band,
                  from: _from,
                  to: _to,
                  open: grow.value,
                  finger: _finger.value,
                  fill: fill,
                  rim: Colors.white.withValues(alpha: tint.dark ? 0.16 : 0.7),
                  thumb: scheme.primary,
                );
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(painter: layer(_DialLayer.shadow)),
                    if (glass)
                      ClipPath(
                        clipper: _BandClipper(layer(_DialLayer.fill)),
                        child: BackdropFilter(
                          filter: ui.ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                          child: ColoredBox(
                            color: fill.withValues(alpha: (tint.dark ? 0.62 : 0.7) * grow.value.clamp(0.0, 1.0)),
                          ),
                        ),
                      )
                    else
                      CustomPaint(painter: layer(_DialLayer.fill)),
                    CustomPaint(painter: layer(_DialLayer.over)),
                  ],
                );
              },
            ),
          ),
        ),
        // Who it would be, inside the curve where no finger is.
        ValueListenableBuilder(
          valueListenable: _finger,
          builder: (context, _, _) {
            final name = _over == null ? null : widget.options[_over!].name;
            final spot = at((_from + _to) / 2, radius * 0.46);
            return Positioned(
              left: spot.dx - 80,
              top: spot.dy - 14,
              width: 160,
              child: IgnorePointer(
                child: AnimatedSwitcher(
                  duration: AppMotion.of(context, AppMotion.quick),
                  child: name == null
                      ? const SizedBox(key: ValueKey('nobody'), height: 28)
                      : Center(
                          key: ValueKey(name),
                          child: DecoratedBox(
                            decoration: ShapeDecoration(color: scheme.inverseSurface, shape: const StadiumBorder()),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: scheme.onInverseSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            );
          },
        ),
        for (final (index, option) in widget.options.indexed)
          AnimatedBuilder(
            animation: Listenable.merge([_open, _finger]),
            builder: (context, child) {
              // Each comes a moment after the one before, out along its own line.
              final arrive = Interval(
                math.min(0.45, index * 0.06),
                math.min(1.0, 0.6 + index * 0.06),
                curve: AppMotion.glide,
              ).transform(_open.value);
              final angle = _angleOf(index), finger = _finger.value;
              // Near the finger it grows and leans out; next to it, a little.
              final near = finger == null ? 0.0 : math.exp(-math.pow((finger - angle) * radius / (_item * 0.85), 2));
              final spot = at(angle, radius * (0.3 + 0.7 * arrive) + 9 * near);
              return Positioned(
                left: spot.dx - _item / 2,
                top: spot.dy - _item / 2,
                child: Opacity(
                  opacity: arrive.clamp(0.0, 1.0),
                  child: Transform.scale(scale: (0.6 + 0.4 * arrive) * (1 + 0.3 * near), child: child),
                ),
              );
            },
            child: _Choice(
              option: option,
              size: _item,
              selected: option.id == widget.selected,
              onTap: () => _pick(index),
            ),
          ),
      ],
    );
  }
}

enum _DialLayer { shadow, fill, over }

/// The band the faces sit on: a quarter ring out of the corner. Painted in layers, so glass
/// can lie between its shadow and its rim; under the finger a soft light follows it.
class _DialPainter extends CustomPainter {
  _DialPainter({
    required this.layer,
    required this.centre,
    required this.radius,
    required this.band,
    required this.from,
    required this.to,
    required this.open,
    required this.finger,
    required this.fill,
    required this.rim,
    required this.thumb,
  });

  final _DialLayer layer;
  final Offset centre;
  final double radius;
  final double band;
  final double from;
  final double to;
  final double open;
  final double? finger;
  final Color fill;
  final Color rim;
  final Color thumb;

  double get _far => radius * (0.3 + 0.7 * open);

  /// The band's outline: two arcs joined by round ends.
  Path outline() {
    final far = _far, half = band * (0.55 + 0.45 * open);
    // Angles here run from the left of the key down; the canvas counts from the right, clockwise.
    final start = math.pi - (from + (to - from) * open) - 0.1, sweep = (to - from) * open + 0.2;
    Offset on(double r, double angle) => centre + Offset(math.cos(angle), math.sin(angle)) * r;
    final outer = Rect.fromCircle(center: centre, radius: far + half);
    final inner = Rect.fromCircle(center: centre, radius: far - half);
    return Path()
      ..moveTo(on(far + half, start).dx, on(far + half, start).dy)
      ..arcTo(outer, start, sweep, false)
      ..arcToPoint(on(far - half, start + sweep), radius: Radius.circular(half))
      ..arcTo(inner, start + sweep, -sweep, false)
      ..arcToPoint(on(far + half, start), radius: Radius.circular(half))
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (open <= 0) return;
    final path = outline(), shown = open.clamp(0.0, 1.0);
    switch (layer) {
      case _DialLayer.shadow:
        canvas.drawPath(
          path.shift(const Offset(0, 10)),
          Paint()
            ..color = Colors.black.withValues(alpha: 0.2 * shown)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
        );
      case _DialLayer.fill:
        canvas.drawPath(path, Paint()..color = fill.withValues(alpha: shown));
      case _DialLayer.over:
        // A lit edge, brighter where the light comes from.
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..shader = ui.Gradient.linear(path.getBounds().topLeft, path.getBounds().bottomRight, [
              rim.withValues(alpha: rim.a * shown),
              rim.withValues(alpha: rim.a * 0.25 * shown),
            ]),
        );
        if (finger case final finger?) {
          final spot = centre + Offset(-math.cos(finger), math.sin(finger)) * _far;
          canvas.drawCircle(
            spot,
            band + 6,
            Paint()
              ..shader = ui.Gradient.radial(
                spot,
                band + 6,
                [thumb.withValues(alpha: 0.34), thumb.withValues(alpha: 0.12), thumb.withValues(alpha: 0)],
                const [0, 0.62, 1],
              ),
          );
          canvas.drawCircle(
            spot,
            band - 4,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2
              ..color = thumb.withValues(alpha: 0.45),
          );
        }
    }
  }

  @override
  bool shouldRepaint(_DialPainter old) =>
      old.open != open || old.finger != finger || old.centre != centre || old.radius != radius || old.fill != fill;
}

class _BandClipper extends CustomClipper<Path> {
  _BandClipper(this.band);

  final _DialPainter band;

  @override
  Path getClip(Size size) => band.open <= 0 ? Path() : band.outline();

  @override
  bool shouldReclip(_BandClipper old) => band.shouldRepaint(old.band);
}

/// Everybody, or one agent's mark.
class _Face extends StatelessWidget {
  const _Face(this.who, {required this.size});

  final HiveRecipient who;
  final double size;

  @override
  Widget build(BuildContext context) => who.id == null
      ? Icon(AppIcons.team, size: size * 0.86, color: Theme.of(context).colorScheme.onSurfaceVariant)
      : HiveMark(who.agent, name: who.name, size: size);
}

class _Choice extends StatelessWidget {
  const _Choice({required this.option, required this.size, required this.selected, required this.onTap});

  final HiveRecipient option;
  final double size;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: option.name,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.square(
          dimension: size,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: CircleBorder(side: selected ? BorderSide(color: scheme.primary, width: 1.5) : BorderSide.none),
            ),
            child: Center(child: _Face(option, size: size * 0.74)),
          ),
        ),
      ),
    );
  }
}
