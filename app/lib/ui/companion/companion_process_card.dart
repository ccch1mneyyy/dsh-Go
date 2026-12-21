// Unified Thinking + Tool Call Process UI for 伙伴小屋:
// - [CompanionProcessCard]: whisper-quiet frosted-glass capsule unifying a turn's
//   thinking & tool steps (serene 1-line collapsed summary, airy expandable well +
//   StreamThread timeline with embedded tool sub-cards).
// - [CompanionLiveProcessPill]: sleek unified live stage pill for active tool runs
//   or live thinking previews when the user opts into showing process details.
// - [CompanionProcessToggleButton]: restrained circular frosted-glass top-bar toggle.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../companion/companion_tool_state.dart' show CompanionLiveTool;
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../chat/render/markdown_body.dart';
import '../chat/run_info.dart' show formatSpan;
import '../chat/widgets/live_clock.dart';
import '../chat/widgets/stream_row.dart' show StreamThread;
import '../chat/widgets/thinking_pill.dart' show ThinkingTicker, thinkingPreview;
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart' show QuietArc;
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../common/text_shimmer.dart';
import '../common/think_glyph.dart';
import '../common/tool_glyph.dart';
import '../fx/orbs/thinking_orb.dart';
import '../hive/hive_map.dart' show HiveTint;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'companion_backdrop.dart' show companionCardGlass;
import 'companion_tool_card.dart';

/// Unified frosted-glass process capsule for a Companion turn's thinking and
/// tool calls. Collapsed by default into a single serene line; expands smoothly
/// without layout jump into a softly accented thinking well and/or a delicate
/// [StreamThread] rail of embedded [CompanionToolCard] steps.
class CompanionProcessCard extends StatefulWidget {
  const CompanionProcessCard({
    super.key,
    this.thinkingText,
    this.thinkingStreaming = false,
    this.thinkingDuration,
    this.tools = const [],
    this.onOpenRoom,
    this.initiallyExpanded = false,
  });

  final String? thinkingText;
  final bool thinkingStreaming;
  final Duration? thinkingDuration;
  final List<CompanionToolEntry> tools;
  final ValueChanged<String>? onOpenRoom;
  final bool initiallyExpanded;

  @override
  State<CompanionProcessCard> createState() => _CompanionProcessCardState();
}

class _CompanionProcessCardState extends State<CompanionProcessCard> {
  static const _cardRadius = BorderRadius.all(Radius.circular(16));
  static const _expandDuration = Duration(milliseconds: 260);

  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    Feel.tick();
    setState(() => _expanded = !_expanded);
  }

  GlassStyle _capsuleStyle(
    BuildContext context, {
    required bool active,
    required bool hasFailed,
    required bool hasAttention,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final base = companionCardGlass(context);
    final quiet = base.copyWith(
      blurSigma: 0,
      fill: base.fill.withValues(alpha: dark ? 0.54 : 0.72),
      fallbackFill: base.fallbackFill.withValues(alpha: dark ? 0.86 : 0.92),
      hairline: dark ? Colors.white.withValues(alpha: 0.11) : scheme.onSurface.withValues(alpha: 0.075),
      rim: dark ? Colors.white.withValues(alpha: 0.20) : Colors.white.withValues(alpha: 0.94),
      shadows: [
        BoxShadow(
          color: (dark ? Colors.black : scheme.shadow).withValues(alpha: dark ? 0.22 : 0.065),
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
        BoxShadow(
          color: (dark ? Colors.black : scheme.shadow).withValues(alpha: dark ? 0.10 : 0.025),
          blurRadius: 4,
          offset: const Offset(0, 1),
        ),
      ],
    );

    if (active) {
      return quiet.copyWith(
        fill: Color.alphaBlend(scheme.primary.withValues(alpha: dark ? 0.08 : 0.045), quiet.fill),
        fallbackFill: Color.alphaBlend(scheme.primary.withValues(alpha: dark ? 0.09 : 0.045), quiet.fallbackFill),
        hairline: scheme.primary.withValues(alpha: dark ? 0.34 : 0.24),
        rim: scheme.primary.withValues(alpha: dark ? 0.24 : 0.16),
      );
    }
    if (hasFailed) {
      return quiet.copyWith(
        fill: Color.alphaBlend(dsh.danger.withValues(alpha: dark ? 0.06 : 0.035), quiet.fill),
        hairline: dsh.danger.withValues(alpha: dark ? 0.34 : 0.24),
        rim: dsh.danger.withValues(alpha: dark ? 0.18 : 0.12),
      );
    }
    if (hasAttention) {
      return quiet.copyWith(
        fill: Color.alphaBlend(dsh.warning.withValues(alpha: dark ? 0.06 : 0.035), quiet.fill),
        hairline: dsh.warning.withValues(alpha: dark ? 0.32 : 0.24),
        rim: dsh.warning.withValues(alpha: dark ? 0.18 : 0.12),
      );
    }
    return quiet;
  }

  @override
  Widget build(BuildContext context) {
    final cleanThinking = widget.thinkingText?.trim() ?? '';
    final hasThinking = cleanThinking.isNotEmpty;
    final tools = widget.tools;
    final hasTools = tools.isNotEmpty;
    if (!hasThinking && !hasTools && !widget.thinkingStreaming) {
      return const SizedBox.shrink();
    }

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = dark ? Color.lerp(scheme.primary, Colors.white, 0.24)! : scheme.primary;

    CompanionToolEntry? activeTool;
    var failedCount = 0;
    var attentionCount = 0;
    var completedCount = 0;
    var hiveCount = 0;
    var toolsMs = 0;

    for (final entry in tools) {
      if (entry.isHiveTool) hiveCount++;
      if (entry.isNeedsApproval || entry.isDenied) {
        attentionCount++;
      } else if (entry.isFailed) {
        failedCount++;
      }
      if (entry.isRunning) {
        activeTool = entry;
      } else {
        completedCount++;
      }
      if (entry.duration case final d?) toolsMs += d.inMilliseconds;
    }

    final anyToolRunning = activeTool != null;
    final active = widget.thinkingStreaming || anyToolRunning;
    final thinkingMs = widget.thinkingDuration?.inMilliseconds ?? 0;
    final totalMs = thinkingMs + toolsMs;
    final showInlineThinkingSpan = !active && hasThinking && hasTools && widget.thinkingDuration != null;
    final showTrailingDuration = !anyToolRunning && totalMs > 0 && !(showInlineThinkingSpan && toolsMs == 0);
    final showCollapsedTicker = widget.thinkingStreaming && !anyToolRunning && hasThinking && !_expanded;

    final semanticSummary = _semanticSummary(
      l10n: l10n,
      activeTool: activeTool,
      thinkingStreaming: widget.thinkingStreaming,
      hasThinking: hasThinking,
      cleanThinking: cleanThinking,
      thinkingDuration: widget.thinkingDuration,
      tools: tools,
    );

    final style = _capsuleStyle(
      context,
      active: active,
      hasFailed: failedCount > 0,
      hasAttention: attentionCount > 0,
    );

    return GlassSurface(
      key: const ValueKey('companion-process-card'),
      tier: GlassTier.card,
      style: style,
      borderRadius: _cardRadius,
      blur: false,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: _expanded,
              label: semanticSummary,
              child: InkWell(
                key: const ValueKey('companion-process-header'),
                onTap: _toggle,
                borderRadius: _cardRadius,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(11, 8, 10, 8),
                    child: Row(
                      spacing: 9,
                      children: [
                        _ProcessLeadEmblem(
                          active: active,
                          activeTool: activeTool,
                          hasTools: hasTools,
                          tools: tools,
                          hiveCount: hiveCount,
                          hasFailed: failedCount > 0,
                          accent: accent,
                          dotRingColor: style.fallbackFill,
                        ),
                        Expanded(
                          child: _buildCenterSummary(
                            context,
                            l10n: l10n,
                            activeTool: activeTool,
                            thinkingStreaming: widget.thinkingStreaming,
                            hasThinking: hasThinking,
                            cleanThinking: cleanThinking,
                            tools: tools,
                            failedCount: failedCount,
                          ),
                        ),
                        if (anyToolRunning && tools.length > 1)
                          _ProgressPill(done: completedCount + 1, total: tools.length)
                        else if (showTrailingDuration)
                          Text(
                            formatSpan(Duration(milliseconds: totalMs)),
                            key: const ValueKey('companion-process-duration'),
                            style: AppType.tabular(
                              theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary, fontSize: 11.5),
                            ),
                          ),
                        AnimatedRotation(
                          turns: _expanded ? 0.5 : 0.0,
                          duration: AppMotion.of(context, AppMotion.quick),
                          curve: AppMotion.collapseCurve,
                          child: Icon(AppIcons.expand, size: 15, color: dsh.textTertiary),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SmoothSize(
              duration: AppMotion.of(context, AppMotion.quick),
              curve: AppMotion.glide,
              alignment: AlignmentDirectional.topStart,
              child: showCollapsedTicker
                  ? Padding(
                      key: const ValueKey('companion-process-live-ticker'),
                      padding: const EdgeInsets.fromLTRB(42, 0, 14, 10),
                      child: ThinkingTicker(text: widget.thinkingText!),
                    )
                  : const SizedBox.shrink(),
            ),
            ExpandReveal(
              open: _expanded,
              duration: _expandDuration,
              curve: AppMotion.collapseCurve,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(11, 2, 11, 11),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasThinking)
                      _ThinkingWell(
                        key: const ValueKey('companion-process-thinking-well'),
                        text: cleanThinking,
                        streaming: widget.thinkingStreaming,
                        duration: widget.thinkingDuration,
                        accent: accent,
                      ),
                    if (hasThinking && hasTools)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                        child: _SoftHairlineDivider(),
                      ),
                    if (hasTools) ...[
                      if (hasThinking)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(2, 0, 2, 6),
                          child: Text(
                            l10n.companionProcessToolsHeader(tools.length),
                            style: AppType.eyebrow(
                              color: dsh.textTertiary,
                            ).copyWith(fontSize: 10.5, letterSpacing: 0.35),
                          ),
                        ),
                      StreamThread(
                        key: const ValueKey('companion-process-tools-rail'),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 5,
                          children: [
                            for (final entry in tools)
                              CompanionToolCard(
                                key: ValueKey('companion-process-tool-${entry.id}'),
                                entry: entry,
                                onOpenRoom: widget.onOpenRoom,
                                embedded: true,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenterSummary(
    BuildContext context, {
    required L10n l10n,
    required CompanionToolEntry? activeTool,
    required bool thinkingStreaming,
    required bool hasThinking,
    required String cleanThinking,
    required List<CompanionToolEntry> tools,
    required int failedCount,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primaryTextStyle = theme.textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w500,
      fontSize: 13,
      color: scheme.onSurface.withValues(alpha: dark ? 0.90 : 0.86),
    );
    final subtleTextStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12.5,
      color: dsh.textTertiary,
      height: 1.25,
    );

    // 1. Active tool running.
    if (activeTool != null) {
      final target = companionToolTargetLabel(activeTool);
      final label = target != null && target.isNotEmpty ? '${activeTool.verb} · $target' : activeTool.verb;
      return TextShimmer(
        label,
        active: true,
        exclusive: true,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: primaryTextStyle?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface),
      );
    }

    // 2. Active thinking (no tool running).
    if (thinkingStreaming) {
      return TextShimmer(
        l10n.companionProcessThinkingActive,
        active: true,
        exclusive: true,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: primaryTextStyle?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface),
      );
    }

    // 3. Settled thinking + tools.
    if (hasThinking && tools.isNotEmpty) {
      final thinkingPart = widget.thinkingDuration != null
          ? l10n.companionProcessThinkingSpan(formatSpan(widget.thinkingDuration!))
          : l10n.chatThinking;
      final toolsPart = tools.length == 1
          ? _singleToolHeadline(tools.single)
          : companionToolCategorySummary(l10n, tools);
      return Row(
        spacing: 6,
        children: [
          Flexible(
            child: Text(
              '$thinkingPart · $toolsPart',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: primaryTextStyle,
            ),
          ),
          if (failedCount > 0) _SoftFailedPill(label: l10n.companionToolFailedCount(failedCount)),
        ],
      );
    }

    // 4. Settled thinking only.
    if (hasThinking) {
      final preview = thinkingPreview(cleanThinking);
      return Row(
        children: [
          Text(
            l10n.chatThinking,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w500,
              fontSize: 12.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (preview.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: SizedBox.square(
                dimension: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: dsh.textTertiary.withValues(alpha: 0.7), shape: BoxShape.circle),
                ),
              ),
            ),
            Expanded(
              child: Text(
                preview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: subtleTextStyle,
              ),
            ),
          ],
        ],
      );
    }

    // 5. Settled tools only.
    if (tools.length == 1) {
      final single = tools.single;
      final roomTitle = single.resolvedRoomTitle;
      final hasRoom = roomTitle != null && roomTitle.isNotEmpty;
      final target = hasRoom ? null : companionToolTargetLabel(single);
      return Row(
        spacing: 6,
        children: [
          Flexible(
            child: Text(
              single.verb,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: primaryTextStyle,
            ),
          ),
          if (hasRoom)
            _CompactContextChip(icon: AppIcons.hive, label: roomTitle, accented: true)
          else if (target != null && target.isNotEmpty)
            Flexible(
              child: Text(
                target,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: subtleTextStyle,
              ),
            ),
          if (failedCount > 0) _SoftFailedPill(label: l10n.companionToolFailedCount(failedCount)),
        ],
      );
    }

    return Row(
      spacing: 6,
      children: [
        Flexible(
          child: Text(
            companionToolCategorySummary(l10n, tools),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: primaryTextStyle,
          ),
        ),
        if (failedCount > 0) _SoftFailedPill(label: l10n.companionToolFailedCount(failedCount)),
      ],
    );
  }

  static String _singleToolHeadline(CompanionToolEntry entry) {
    final room = entry.resolvedRoomTitle;
    if (room != null && room.isNotEmpty) return '${entry.verb} · $room';
    return entry.verb;
  }

  static String _semanticSummary({
    required L10n l10n,
    required CompanionToolEntry? activeTool,
    required bool thinkingStreaming,
    required bool hasThinking,
    required String cleanThinking,
    required Duration? thinkingDuration,
    required List<CompanionToolEntry> tools,
  }) {
    if (activeTool != null) {
      final target = companionToolTargetLabel(activeTool);
      return target != null && target.isNotEmpty ? '${activeTool.verb} $target' : activeTool.verb;
    }
    if (thinkingStreaming) return l10n.companionProcessThinkingActive;
    if (hasThinking && tools.isNotEmpty) {
      final thinkingPart = thinkingDuration != null
          ? l10n.companionProcessThinkingSpan(formatSpan(thinkingDuration))
          : l10n.chatThinking;
      final toolsPart = tools.length == 1
          ? _singleToolHeadline(tools.single)
          : companionToolCategorySummary(l10n, tools);
      return '$thinkingPart · $toolsPart';
    }
    if (hasThinking) {
      final preview = thinkingPreview(cleanThinking);
      return preview.isNotEmpty ? '${l10n.chatThinking} · $preview' : l10n.chatThinking;
    }
    if (tools.length == 1) return _singleToolHeadline(tools.single);
    return companionToolCategorySummary(l10n, tools);
  }
}

/// Unified live stage pill for 伙伴小屋 when the user enabled `showProcess`.
///
/// Renders [SizedBox.shrink] when neither [liveTool] nor [liveThinking] is
/// active. Uses [SmoothSize] and a reduced-motion-safe fade to transition
/// between live tool execution and live thinking preview, showing elapsed time
/// only once `>= 2s` per `flutter-motion` §5.
class CompanionLiveProcessPill extends StatelessWidget {
  const CompanionLiveProcessPill({
    super.key,
    this.liveTool,
    this.liveThinking,
    this.thinkingStartedAt,
    this.onTap,
    this.elapsed,
    this.grouped = false,
  });

  final CompanionLiveTool? liveTool;
  final String? liveThinking;
  final DateTime? thinkingStartedAt;
  final VoidCallback? onTap;

  /// Optional explicit elapsed override for deterministic tests & previews.
  final Duration? elapsed;

  /// Shares one backdrop filter sample when placed inside a `BackdropGroup`.
  final bool grouped;

  static const _showElapsedAfter = Duration(seconds: 2);

  @override
  Widget build(BuildContext context) {
    final tool = liveTool;
    final cleanThinking = liveThinking?.trim() ?? '';
    final hasThinking = cleanThinking.isNotEmpty;

    final Widget content;
    if (tool != null) {
      content = _LiveToolStagePill(
        key: ValueKey('companion-live-process-tool-${tool.name}'),
        tool: tool,
        elapsed: elapsed,
        grouped: grouped,
        onTap: onTap,
      );
    } else if (hasThinking) {
      content = _LiveThinkingStagePill(
        key: const ValueKey('companion-live-process-thinking'),
        text: liveThinking!,
        startedAt: thinkingStartedAt,
        elapsed: elapsed,
        grouped: grouped,
        onTap: onTap,
      );
    } else {
      content = const SizedBox.shrink(key: ValueKey('companion-live-process-empty'));
    }

    final duration = AppMotion.of(context, AppMotion.quick);
    if (duration == Duration.zero) {
      return content;
    }

    return SmoothSize(
      duration: duration,
      curve: AppMotion.glide,
      alignment: AlignmentDirectional.bottomStart,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: AppMotion.enter,
        switchOutCurve: AppMotion.exit,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          alignment: AlignmentDirectional.bottomStart,
          children: [...previousChildren, ?currentChild],
        ),
        transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
        child: content,
      ),
    );
  }
}

/// Restrained circular frosted-glass top-bar toggle button (`40dp` hit area)
/// for full-screen `CompanionLog` to toggle thinking & tool process visibility.
class CompanionProcessToggleButton extends StatelessWidget {
  const CompanionProcessToggleButton({
    super.key,
    required this.enabled,
    required this.onToggle,
    this.grouped = false,
  });

  final bool enabled;
  final VoidCallback onToggle;
  final bool grouped;

  static const _size = 40.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final surfaces = DshSurfaces.of(context);
    final dark = theme.brightness == Brightness.dark;
    final tooltip = enabled ? l10n.companionProcessToggleHide : l10n.companionProcessToggleShow;

    final style = enabled
        ? surfaces.chrome.copyWith(
            fill: Color.lerp(surfaces.chrome.fill, scheme.primary, dark ? 0.26 : 0.16),
            fallbackFill: Color.lerp(surfaces.chrome.fallbackFill, scheme.primary, dark ? 0.22 : 0.13),
            hairline: scheme.primary.withValues(alpha: dark ? 0.52 : 0.36),
            rim: scheme.primary.withValues(alpha: dark ? 0.32 : 0.24),
          )
        : surfaces.chrome.copyWith(
            fill: surfaces.chrome.fill.withValues(alpha: dark ? 0.56 : 0.68),
            fallbackFill: surfaces.chrome.fallbackFill.withValues(alpha: dark ? 0.88 : 0.92),
          );

    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        toggled: enabled,
        child: Pressable(
          key: const ValueKey('companion-process-toggle-button'),
          onTap: onToggle,
          semanticLabel: tooltip,
          child: GlassSurface(
            tier: GlassTier.chrome,
            style: style,
            grouped: grouped,
            circle: true,
            child: SizedBox.square(
              dimension: _size,
              child: AnimatedSwitcher(
                duration: AppMotion.of(context, AppMotion.quick),
                child: Icon(
                  AppIcons.trajectory,
                  key: ValueKey(enabled),
                  size: 18,
                  color: enabled ? scheme.primary : dsh.textTertiary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Internal visual building blocks ──────────────────────────────────────────

class _ProcessLeadEmblem extends StatelessWidget {
  const _ProcessLeadEmblem({
    required this.active,
    required this.activeTool,
    required this.hasTools,
    required this.tools,
    required this.hiveCount,
    required this.hasFailed,
    required this.accent,
    required this.dotRingColor,
  });

  final bool active;
  final CompanionToolEntry? activeTool;
  final bool hasTools;
  final List<CompanionToolEntry> tools;
  final int hiveCount;
  final bool hasFailed;
  final Color accent;
  final Color dotRingColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;

    Widget emblem;
    if (active) {
      final orbState = activeTool != null ? companionToolOrbState(activeTool!) : OrbState.breathing;
      emblem = SizedBox.square(
        dimension: 22,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: accent.withValues(alpha: dark ? 0.16 : 0.10),
            shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(7.5))),
          ),
          child: Center(
            child: ThinkingOrb(state: orbState, size: OrbSize.px20, displaySize: 16, ink: OrbInk.tint(accent)),
          ),
        ),
      );
    } else if (!hasTools) {
      emblem = SizedBox.square(
        dimension: 22,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: accent.withValues(alpha: dark ? 0.14 : 0.09),
            shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(7.5))),
          ),
          child: Center(child: ThinkGlyph(size: 13.5, color: accent.withValues(alpha: 0.90))),
        ),
      );
    } else if (tools.length == 1) {
      emblem = ToolGlyph(name: tools.single.name, size: 22);
    } else if (hiveCount > 0) {
      final hiveTint = HiveTint.of(context);
      emblem = SizedBox.square(
        dimension: 22,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: hiveTint.honey.withValues(alpha: dark ? 0.18 : 0.13),
            shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(7.5))),
          ),
          child: Icon(AppIcons.hive, size: 13.5, color: hiveTint.honey),
        ),
      );
    } else {
      emblem = ToolGlyph(name: tools.first.name, size: 22);
    }

    if (!hasFailed || active) return emblem;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        emblem,
        Positioned(
          top: -1.5,
          right: -1.5,
          child: Container(
            key: const ValueKey('companion-process-error-dot'),
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: dsh.danger,
              shape: BoxShape.circle,
              border: Border.all(color: dotRingColor, width: 1.2),
            ),
          ),
        ),
      ],
    );
  }
}

class _ThinkingWell extends StatelessWidget {
  const _ThinkingWell({
    super.key,
    required this.text,
    required this.streaming,
    required this.duration,
    required this.accent,
  });

  final String text;
  final bool streaming;
  final Duration? duration;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: scheme.onSurface.withValues(alpha: dark ? 0.045 : 0.032),
        shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
      ),
      child: Stack(
        children: [
          Positioned(
            left: 10,
            top: 10,
            bottom: 10,
            width: 2,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.all(Radius.circular(1)),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    accent.withValues(alpha: dark ? 0.62 : 0.50),
                    accent.withValues(alpha: dark ? 0.16 : 0.12),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 9, 12, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ThinkGlyph(size: 11.5, color: accent.withValues(alpha: 0.84)),
                    const SizedBox(width: 5),
                    Text(
                      l10n.companionProcessThinkingHeader,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.25,
                      ),
                    ),
                    const Spacer(),
                    if (duration case final d?)
                      Text(
                        formatSpan(d),
                        style: AppType.tabular(
                          theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary, fontSize: 11),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Theme(
                  data: theme.copyWith(
                    textTheme: theme.textTheme.copyWith(
                      bodyLarge: theme.textTheme.bodyLarge?.copyWith(fontSize: 14.5, height: 1.56),
                    ),
                  ),
                  child: MarkdownBody(text: text, streaming: streaming, secondary: true, selectable: false),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SoftHairlineDivider extends StatelessWidget {
  const _SoftHairlineDivider();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final line = theme.colorScheme.outlineVariant;
    return SizedBox(
      height: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              line.withValues(alpha: 0),
              line.withValues(alpha: dark ? 0.42 : 0.52),
              line.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
  }
}

class _SoftFailedPill extends StatelessWidget {
  const _SoftFailedPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    return DecoratedBox(
      key: const ValueKey('companion-process-failed-pill'),
      decoration: ShapeDecoration(
        color: dsh.danger.withValues(alpha: dark ? 0.16 : 0.10),
        shape: StadiumBorder(side: BorderSide(color: dsh.danger.withValues(alpha: dark ? 0.28 : 0.20), width: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: dsh.danger,
            fontWeight: FontWeight.w600,
            fontSize: 10.5,
            height: 1.15,
          ),
        ),
      ),
    );
  }
}

class _ProgressPill extends StatelessWidget {
  const _ProgressPill({required this.done, required this.total});

  final int done;
  final int total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return DecoratedBox(
      key: const ValueKey('companion-process-progress'),
      decoration: ShapeDecoration(
        color: scheme.primary.withValues(alpha: dark ? 0.18 : 0.10),
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Text(
          '$done/$total',
          style: AppType.tabular(
            theme.textTheme.labelSmall!.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
              fontSize: 11,
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactContextChip extends StatelessWidget {
  const _CompactContextChip({required this.icon, required this.label, this.accented = false});

  final IconData icon;
  final String label;
  final bool accented;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final fg = accented ? scheme.primary : scheme.onSurfaceVariant;
    final bg = accented
        ? scheme.primary.withValues(alpha: dark ? 0.17 : 0.10)
        : scheme.onSurface.withValues(alpha: dark ? 0.08 : 0.05);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: bg,
        shape: StadiumBorder(
          side: accented
              ? BorderSide(color: scheme.primary.withValues(alpha: dark ? 0.26 : 0.16), width: 0.5)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 3.5,
          children: [
            Icon(icon, size: 10.5, color: fg),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 108),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w600,
                  fontSize: 11,
                  height: 1.15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

GlassStyle _livePillStyle(BuildContext context) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final dark = theme.brightness == Brightness.dark;
  final base = companionCardGlass(context);
  final tint = scheme.primary.withValues(alpha: dark ? 0.08 : 0.045);
  return base.copyWith(
    fill: Color.alphaBlend(tint, base.fill.withValues(alpha: dark ? 0.62 : 0.76)),
    fallbackFill: Color.alphaBlend(tint, base.fallbackFill.withValues(alpha: dark ? 0.78 : 0.86)),
    hairline: scheme.primary.withValues(alpha: dark ? 0.36 : 0.25),
    rim: dark ? Colors.white.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.95),
  );
}

class _LiveToolStagePill extends StatelessWidget {
  const _LiveToolStagePill({
    super.key,
    required this.tool,
    required this.elapsed,
    required this.grouped,
    required this.onTap,
  });

  final CompanionLiveTool tool;
  final Duration? elapsed;
  final bool grouped;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final verb = ToolGlyphs.labelFor(tool.name);
    final cleanTarget = tool.target?.trim();
    final label = cleanTarget != null && cleanTarget.isNotEmpty ? '$verb · $cleanTarget' : verb;

    Widget buildBody(Duration? currentElapsed) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final dsh = DshColors.of(context);
      final showElapsed = currentElapsed != null && currentElapsed >= CompanionLiveProcessPill._showElapsedAfter;

      final pill = GlassSurface(
        key: const ValueKey('companion-live-process-pill'),
        tier: GlassTier.pill,
        style: _livePillStyle(context),
        grouped: grouped,
        stadium: true,
        padding: const EdgeInsets.fromLTRB(7, 5.5, 12, 5.5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 7,
          children: [
            ToolGlyph(name: tool.name, size: 18),
            Flexible(
              child: TextShimmer(
                label,
                active: true,
                exclusive: true,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
            SmoothSize(
              duration: AppMotion.of(context, AppMotion.quick),
              alignment: AlignmentDirectional.centerEnd,
              child: showElapsed
                  ? Row(
                      key: const ValueKey('companion-live-process-elapsed'),
                      mainAxisSize: MainAxisSize.min,
                      spacing: 5,
                      children: [
                        if (AppMotion.fluid(context))
                          QuietArc(size: 11, color: scheme.primary)
                        else
                          ThinkingOrb(state: OrbState.working, size: OrbSize.px20, displaySize: 13),
                        Text(
                          formatSpan(Duration(seconds: currentElapsed.inSeconds)),
                          style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary)),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );

      return onTap == null ? pill : Pressable(onTap: onTap, semanticLabel: label, child: pill);
    }

    if (elapsed != null) return buildBody(elapsed);
    return LiveElapsed(since: tool.startedAt, builder: (_, liveElapsed) => buildBody(liveElapsed));
  }
}

class _LiveThinkingStagePill extends StatelessWidget {
  const _LiveThinkingStagePill({
    super.key,
    required this.text,
    required this.startedAt,
    required this.elapsed,
    required this.grouped,
    required this.onTap,
  });

  final String text;
  final DateTime? startedAt;
  final Duration? elapsed;
  final bool grouped;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    Widget buildBody(Duration? currentElapsed) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final dsh = DshColors.of(context);
      final dark = theme.brightness == Brightness.dark;
      final accent = dark ? Color.lerp(scheme.primary, Colors.white, 0.24)! : scheme.primary;
      final showElapsed = currentElapsed != null && currentElapsed >= CompanionLiveProcessPill._showElapsedAfter;

      final pill = LayoutBuilder(
        builder: (context, constraints) {
          final fallbackWidth = math.min(290.0, math.max(180.0, MediaQuery.sizeOf(context).width - 48));
          final width = constraints.hasBoundedWidth ? math.min(constraints.maxWidth, 340.0) : fallbackWidth;

          return SizedBox(
            width: width,
            child: GlassSurface(
              key: const ValueKey('companion-live-process-pill'),
              tier: GlassTier.pill,
              style: _livePillStyle(context),
              grouped: grouped,
              borderRadius: const BorderRadius.all(Radius.circular(18)),
              padding: const EdgeInsets.fromLTRB(11, 8, 12, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    spacing: 7,
                    children: [
                      ThinkingOrb(
                        state: OrbState.breathing,
                        size: OrbSize.px20,
                        displaySize: 16,
                        ink: OrbInk.tint(accent),
                      ),
                      Expanded(
                        child: TextShimmer(
                          l10n.companionProcessThinkingActive,
                          active: true,
                          exclusive: true,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      SmoothSize(
                        duration: AppMotion.of(context, AppMotion.quick),
                        alignment: AlignmentDirectional.centerEnd,
                        child: showElapsed
                            ? Text(
                                formatSpan(Duration(seconds: currentElapsed.inSeconds)),
                                key: const ValueKey('companion-live-process-elapsed'),
                                style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary)),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 5, left: 23),
                    child: ThinkingTicker(text: text),
                  ),
                ],
              ),
            ),
          );
        },
      );

      return onTap == null
          ? pill
          : Pressable(onTap: onTap, semanticLabel: l10n.companionProcessThinkingActive, child: pill);
    }

    if (elapsed != null || startedAt == null) return buildBody(elapsed);
    return LiveElapsed(since: startedAt, builder: (_, liveElapsed) => buildBody(liveElapsed));
  }
}
