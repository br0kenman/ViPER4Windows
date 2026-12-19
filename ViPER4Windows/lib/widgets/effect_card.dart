import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Machined anodized DSP rack module card (EqualizerAPO hardware console style).
///
/// Houses a passive left status LED, hairline border, subtle `1px` top bevel,
/// vertical `3px` active left spine rail, EXACTLY ONE interactive right-side
/// `ToggleSwitch` with fixed-width `ON`/`OFF` label, and optional expand/collapse
/// disclosure. Passing `child == null` renders a header-only toggle strip whose
/// `ToggleSwitch` stays vertically pixel-aligned with sibling expandable cards.
class EffectCard extends StatefulWidget {
  final String title;
  final String? subtitle;
  final bool enabled;
  final bool masterEnabled;
  final ValueChanged<bool> onToggle;
  final Widget? child;
  final bool initiallyExpanded;
  final bool collapsible;
  final Key? toggleKey;

  const EffectCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.enabled,
    this.masterEnabled = true,
    required this.onToggle,
    this.child,
    this.initiallyExpanded = false,
    this.collapsible = true,
    this.toggleKey,
  });

  @override
  State<EffectCard> createState() => _EffectCardState();
}

class _EffectCardState extends State<EffectCard> {
  late bool _expanded;
  bool _hovered = false;

  bool get _hasBody => widget.child != null;
  bool get _canCollapse => _hasBody && widget.collapsible;

  @override
  void initState() {
    super.initState();
    _expanded = _hasBody && (widget.initiallyExpanded || !widget.collapsible);
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.masterEnabled;
    // Scale header minimum height with system text scaler so title-only and
    // title+subtitle collapsed headers stay uniform even at 125%–150% Windows DPI.
    final headerMinH = math.max(
      44.0,
      MediaQuery.textScalerOf(context).scale(32.0) + 12.0,
    );

    return AnimatedOpacity(
      opacity: widget.masterEnabled ? 1.0 : 0.52,
      duration: const Duration(milliseconds: 140),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              color: AppColors.cardBackground,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(
                color: active
                    ? AppColors.accent.withValues(alpha: _hovered ? 0.65 : 0.45)
                    : (_hovered ? AppColors.hairlineHover : AppColors.hairline),
                width: 1.0,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(1.5),
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Subtle 1px machined top bevel highlight (hardware faceplate seam)
                      Container(height: 1.0, color: AppColors.bevelTop),
                      // Machined DAW/VST module header bar (DPI-uniform minHeight prevents jagged rows)
                      Container(
                        constraints: BoxConstraints(minHeight: headerMinH),
                        color: _hovered
                            ? AppColors.surfaceElevated
                            : AppColors.panelBackground,
                        padding: const EdgeInsets.fromLTRB(12, 5, 8, 5),
                        child: Row(
                          children: [
                            // Passive status LED square (hardware style; single ON/OFF ToggleSwitch sits on right)
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 110),
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(1.5),
                                color: active
                                    ? AppColors.accent
                                    : AppColors.recessedSurface,
                                border: Border.all(
                                  color: active
                                      ? AppColors.accentSoft
                                      : AppColors.hairline,
                                  width: 0.8,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _canCollapse
                                  ? StudioPressable(
                                      onPressed: () =>
                                          setState(() => _expanded = !_expanded),
                                      semanticLabel: _expanded
                                          ? 'Collapse ${widget.title}'
                                          : 'Expand ${widget.title}',
                                      semanticToggled: _expanded,
                                      focusBorderRadius:
                                          BorderRadius.circular(2),
                                      builder: (_, _, _, _) => Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            widget.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.15,
                                              color: active
                                                  ? AppColors.enabledText
                                                  : AppColors.subtitleText,
                                            ),
                                          ),
                                          if (widget.subtitle != null &&
                                              widget.subtitle!.isNotEmpty)
                                            Text(
                                              widget.subtitle!,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: AppColors.subtitleText,
                                              ),
                                            ),
                                        ],
                                      ),
                                    )
                                  : Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          widget.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.15,
                                            color: active
                                                ? AppColors.enabledText
                                                : AppColors.subtitleText,
                                          ),
                                        ),
                                        if (widget.subtitle != null &&
                                            widget.subtitle!.isNotEmpty)
                                          Text(
                                            widget.subtitle!,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: AppColors.subtitleText,
                                            ),
                                          ),
                                      ],
                                    ),
                            ),
                            const SizedBox(width: 8),
                            // Explicit unmistakable ON/OFF ToggleSwitch on the right (EXACTLY ONE per module)
                            Tooltip(
                              message: widget.enabled
                                  ? 'Turn ${widget.title} OFF'
                                  : 'Turn ${widget.title} ON',
                              child: ToggleSwitch(
                                key: widget.toggleKey ??
                                    ValueKey('effect_card_toggle_${widget.title}'),
                                checked: widget.enabled,
                                leadingContent: true,
                                content: LockedTextWidth(
                                  sizerSamples: const ['ON', 'OFF'],
                                  alignment: Alignment.centerRight,
                                  style: const TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                  ),
                                  child: Text(
                                    widget.enabled ? 'ON' : 'OFF',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontFamily: 'Consolas',
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.4,
                                      color: active
                                          ? AppColors.accentText
                                          : AppColors.disabledText,
                                    ),
                                  ),
                                ),
                                onChanged: widget.masterEnabled
                                    ? (v) => widget.onToggle(v)
                                    : null,
                              ),
                            ),
                            if (_canCollapse) ...[
                              const SizedBox(width: 4),
                              StudioPressable(
                                onPressed: () =>
                                    setState(() => _expanded = !_expanded),
                                canRequestFocus: false,
                                semanticLabel: _expanded
                                    ? 'Collapse ${widget.title}'
                                    : 'Expand ${widget.title}',
                                focusBorderRadius: BorderRadius.circular(2),
                                builder: (_, hovered, _, _) => Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                    color: hovered
                                        ? AppColors.surfaceElevated
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                  child: Icon(
                                    _expanded
                                        ? FluentIcons.chevron_up
                                        : FluentIcons.chevron_down,
                                    size: 10,
                                    color: hovered
                                        ? AppColors.enabledText
                                        : AppColors.subtitleText,
                                  ),
                                ),
                              ),
                            ] else if (!_hasBody) ...[
                              // Reserve chevron column width (4 + 18 = 22px) so header-only strips align vertically with expandable cards
                              const SizedBox(width: 22),
                            ],
                          ],
                        ),
                      ),
                      if (_hasBody && _expanded) ...[
                        Container(height: 1, color: AppColors.divider),
                        AnimatedOpacity(
                          opacity: active ? 1.0 : 0.76,
                          duration: const Duration(milliseconds: 120),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 10, 10),
                            child: widget.child!,
                          ),
                        ),
                      ],
                    ],
                  ),
                  // EqualizerAPO machined vertical left spine rail (Stack+Positioned -> zero borderRadius crash!)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 3,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      color: active ? AppColors.accent : AppColors.divider,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
