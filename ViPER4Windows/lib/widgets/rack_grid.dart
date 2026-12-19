import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';

/// Compact pro-audio studio page header with crisp hierarchy and optional
/// live active-FX counter pill.
class StudioPageHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  final int? activeModuleCount;
  final Widget? trailing;

  const StudioPageHeader({
    super.key,
    required this.title,
    required this.subtitle,
    this.activeModuleCount,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final activeCount = activeModuleCount ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.25,
                          color: AppColors.enabledText,
                        ),
                      ),
                    ),
                    if (activeModuleCount != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: activeCount > 0
                              ? AppColors.accent.withValues(alpha: 0.16)
                              : AppColors.recessedSurface,
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(
                            color: activeCount > 0
                                ? AppColors.accent.withValues(alpha: 0.55)
                                : AppColors.hairline,
                            width: 0.8,
                          ),
                        ),
                        child: LockedTextWidth(
                          sizerSamples: const ['99 ACTIVE'],
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.4,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ],
                          ),
                          child: Text(
                            '$activeCount ACTIVE',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.4,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              color: activeCount > 0
                                  ? AppColors.accentText
                                  : AppColors.disabledText,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Strict single-column vertical hardware rack layout (1 module per row at
/// every viewport width so expanding, collapsing, or toggling [EffectCard]
/// modules stays evenly aligned with zero jagged 2-column gaps).
class ResponsiveRackGrid extends StatelessWidget {
  final List<Widget> children;

  const ResponsiveRackGrid({
    super.key,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}
