import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';

/// Machined anodized studio container card with crisp 1px architectural
/// hairline border and zero muddy drop-shadow bloom.
class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final Color? borderColor;
  final Color? backgroundColor;

  const GlassCard({
    super.key,
    required this.child,
    this.padding,
    this.width,
    this.height,
    this.borderColor,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ?? AppColors.cardBackground;
    final flat = AppColors.noGradients;
    return Container(
      width: width,
      height: height,
      padding: padding ?? const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: flat ? bg : null,
        gradient: flat
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.025, 1.0],
                colors: [
                  Color.lerp(bg, Colors.white, AppColors.isStudio ? 0.06 : 0.03)!,
                  bg,
                  bg,
                ],
              ),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: borderColor ?? AppColors.hairline,
          width: 1.0,
        ),
      ),
      child: child,
    );
  }
}
