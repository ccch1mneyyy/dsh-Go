import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/motion.dart';
import '../theme/surfaces.dart';
import 'ui_trace.dart';

/// 边缘渐进模糊原语：在贴边窄带内叠加多层阶梯 [BackdropFilter]，每层用平滑 smoothstep
/// [ShaderMask]（[BlendMode.dstIn]）从清晰侧渐增至边缘，消除顶栏/底栏与滚动内容间的硬分界。
///
/// 性能与降级约定：
/// - 默认仅叠 3 层阶梯模糊并限制在 [height] 窄带内，外层包 [RepaintBoundary] + [ClipRect]；
/// - 当 [enabled] 为 false、主题模糊关闭（`!DshSurfaces.of(context).blurEnabled`）、系统高对比度、
///   `uiTraceNoBlur`、`AppMotion.reduced(context)` 或 `!AppMotion.progressiveBlur(context)` 时，
///   不创建任何 [BackdropFilter]，直接透传 [child]（无 [child] 时返回空盒）。
class ProgressiveBlur extends StatelessWidget {
  const ProgressiveBlur({
    super.key,
    required this.direction,
    required this.height,
    this.maxSigma = 8,
    this.layers = 3,
    this.enabled = true,
    this.child,
  });

  /// 模糊增强的方向：
  /// - [AxisDirection.up]：靠近顶边最模糊、向下渐清（用于顶栏）；
  /// - [AxisDirection.down]：靠近底边最模糊、向上渐清（用于底栏）；
  /// - [AxisDirection.left] / [AxisDirection.right]：向左右边缘渐增。
  final AxisDirection direction;

  /// 渐进模糊带的厚度（垂直方向为高度，水平方向为宽度）。
  final double height;

  /// 最贴边一层的最大高斯模糊半径 σ。
  final double maxSigma;

  /// 阶梯模糊层数（默认 3 层，在 Impeller/GLES 下兼顾柔顺过渡与帧率）。
  final int layers;

  /// 调用方按滚动状态动态启停（如列表未滚到栏下时传 false 避免额外离屏层）。
  final bool enabled;

  /// 可选被遮罩内容；传入时将渐进模糊叠在其对应边缘之上，否则作为独立贴边带渲染。
  final Widget? child;

  static const _maskSamples = 8;
  static final List<double> _maskStops = List<double>.unmodifiable([
    for (var i = 0; i <= _maskSamples; i++) i / _maskSamples,
  ]);
  static final List<Color> _maskColors = List<Color>.unmodifiable([
    for (var i = 0; i <= _maskSamples; i++) Colors.black.withValues(alpha: _smoothstep(i / _maskSamples)),
  ]);

  static final Map<int, ui.ImageFilter> _filterCache = <int, ui.ImageFilter>{};

  static double _smoothstep(double t) => t * t * (3 - 2 * t);

  static ui.ImageFilter _filterFor(double sigma) {
    final key = (sigma * 100).round();
    final cached = _filterCache[key];
    if (cached != null) return cached;
    if (_filterCache.length >= 32) _filterCache.clear();
    return _filterCache[key] = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: ui.TileMode.clamp);
  }

  /// 计算第 [index] 层（从最宽最浅的 0 到最窄最深的 [count]-1）的模糊 σ。
  @visibleForTesting
  static double layerSigma(int index, int count, double maxSigma) {
    final t = (index + 1) / count;
    return maxSigma * math.pow(t, 1.4).toDouble();
  }

  /// 计算第 [index] 层占整条模糊带的长度比例（1.0 递减至 1/[count]）。
  @visibleForTesting
  static double layerFraction(int index, int count) => 1.0 - (index / count);

  @override
  Widget build(BuildContext context) {
    final blurEnabled = Theme.of(context).extension<DshSurfaces>()?.blurEnabled ?? true;
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final active =
        enabled &&
        height > 0 &&
        maxSigma > 0 &&
        layers > 0 &&
        blurEnabled &&
        !highContrast &&
        !uiTraceNoBlur &&
        !AppMotion.reduced(context) &&
        AppMotion.progressiveBlur(context);
    if (!active) return child ?? const SizedBox.shrink();

    final (begin, end) = switch (direction) {
      AxisDirection.up => (Alignment.bottomCenter, Alignment.topCenter),
      AxisDirection.down => (Alignment.topCenter, Alignment.bottomCenter),
      AxisDirection.left => (Alignment.centerRight, Alignment.centerLeft),
      AxisDirection.right => (Alignment.centerLeft, Alignment.centerRight),
    };

    final strip = RepaintBoundary(
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            for (var i = 0; i < layers; i++)
              _positionLayer(
                extent: height * layerFraction(i, layers),
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => LinearGradient(
                    begin: begin,
                    end: end,
                    colors: _maskColors,
                    stops: _maskStops,
                  ).createShader(bounds),
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: _filterFor(layerSigma(i, layers, maxSigma)),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    final inner = child;
    if (inner == null) {
      final vertical = direction == AxisDirection.up || direction == AxisDirection.down;
      return IgnorePointer(
        child: SizedBox(
          width: vertical ? double.infinity : height,
          height: vertical ? height : double.infinity,
          child: strip,
        ),
      );
    }

    return Stack(
      fit: StackFit.passthrough,
      children: [
        inner,
        _positionLayer(
          extent: height,
          child: IgnorePointer(child: strip),
        ),
      ],
    );
  }

  Widget _positionLayer({required double extent, required Widget child}) => switch (direction) {
    AxisDirection.up => Positioned(top: 0, left: 0, right: 0, height: extent, child: child),
    AxisDirection.down => Positioned(bottom: 0, left: 0, right: 0, height: extent, child: child),
    AxisDirection.left => Positioned(left: 0, top: 0, bottom: 0, width: extent, child: child),
    AxisDirection.right => Positioned(right: 0, top: 0, bottom: 0, width: extent, child: child),
  };
}
