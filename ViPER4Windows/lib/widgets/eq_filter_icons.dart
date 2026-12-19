import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/ddc_math.dart';

/// Strongly typed equalizer filter shape shared across Parametric EQ (`0..8`)
/// and Dynamic EQ (`0..7`), preventing integer-index mismatches.
enum EqFilterShape {
  bell('Bell', DdcFilterType.peaking),
  lowShelf('Low Shelf', DdcFilterType.lowShelf),
  highShelf('High Shelf', DdcFilterType.highShelf),
  highPass('Low Cut', DdcFilterType.highPass),
  lowPass('High Cut', DdcFilterType.lowPass),
  bandPass('Band Pass', DdcFilterType.bandPass2),
  notch('Notch', DdcFilterType.notch),
  allPass('All Pass', DdcFilterType.allPass),
  tiltShelf('Tilt Shelf', DdcFilterType.highShelf);

  final String label;
  final DdcFilterType ddcFilterType;

  const EqFilterShape(this.label, this.ddcFilterType);

  /// Display order in the Parametric EQ filter icon strip (most musical shapes first).
  static const List<EqFilterShape> peqOrder = [
    EqFilterShape.bell,
    EqFilterShape.lowShelf,
    EqFilterShape.highShelf,
    EqFilterShape.highPass,
    EqFilterShape.lowPass,
    EqFilterShape.notch,
    EqFilterShape.bandPass,
    EqFilterShape.tiltShelf,
    EqFilterShape.allPass,
  ];

  /// Dynamic EQ supports 8 shapes (all except All Pass).
  static const List<EqFilterShape> dynEqOrder = [
    EqFilterShape.bell,
    EqFilterShape.lowShelf,
    EqFilterShape.highShelf,
    EqFilterShape.highPass,
    EqFilterShape.lowPass,
    EqFilterShape.notch,
    EqFilterShape.bandPass,
    EqFilterShape.tiltShelf,
  ];

  /// Maps `PeqBand.typeIndex` (`0..8`) to [EqFilterShape].
  static EqFilterShape fromPeqType(int typeIndex) {
    switch (typeIndex) {
      case 0:
        return EqFilterShape.lowPass;
      case 1:
        return EqFilterShape.highPass;
      case 2:
        return EqFilterShape.bandPass;
      case 3:
        return EqFilterShape.notch;
      case 4:
        return EqFilterShape.allPass;
      case 5:
        return EqFilterShape.bell;
      case 6:
        return EqFilterShape.lowShelf;
      case 7:
        return EqFilterShape.highShelf;
      case 8:
        return EqFilterShape.tiltShelf;
      default:
        return EqFilterShape.bell;
    }
  }

  /// Maps this [EqFilterShape] back to `PeqBand.typeIndex` (`0..8`).
  int toPeqType() {
    switch (this) {
      case EqFilterShape.lowPass:
        return 0;
      case EqFilterShape.highPass:
        return 1;
      case EqFilterShape.bandPass:
        return 2;
      case EqFilterShape.notch:
        return 3;
      case EqFilterShape.allPass:
        return 4;
      case EqFilterShape.bell:
        return 5;
      case EqFilterShape.lowShelf:
        return 6;
      case EqFilterShape.highShelf:
        return 7;
      case EqFilterShape.tiltShelf:
        return 8;
    }
  }

  /// Maps `DynamicEqState.filterTypes[i]` (`0..7`) to [EqFilterShape].
  static EqFilterShape fromDynEqType(int filterType) {
    switch (filterType) {
      case 0:
        return EqFilterShape.bell;
      case 1:
        return EqFilterShape.lowShelf;
      case 2:
        return EqFilterShape.highShelf;
      case 3:
        return EqFilterShape.lowPass;
      case 4:
        return EqFilterShape.highPass;
      case 5:
        return EqFilterShape.bandPass;
      case 6:
        return EqFilterShape.notch;
      case 7:
        return EqFilterShape.tiltShelf;
      default:
        return EqFilterShape.bell;
    }
  }

  /// Maps this [EqFilterShape] back to `DynamicEqState.filterTypes[i]` (`0..7`).
  int toDynEqType() {
    switch (this) {
      case EqFilterShape.bell:
        return 0;
      case EqFilterShape.lowShelf:
        return 1;
      case EqFilterShape.highShelf:
        return 2;
      case EqFilterShape.lowPass:
        return 3;
      case EqFilterShape.highPass:
        return 4;
      case EqFilterShape.bandPass:
        return 5;
      case EqFilterShape.notch:
        return 6;
      case EqFilterShape.tiltShelf:
        return 7;
      case EqFilterShape.allPass:
        return 0;
    }
  }
}

/// Crisp custom-painted vector glyph representing an EQ filter response curve.
class EqFilterShapeIcon extends StatelessWidget {
  final EqFilterShape shape;
  final bool selected;
  final Color? color;
  final double size;

  const EqFilterShapeIcon({
    super.key,
    required this.shape,
    this.selected = false,
    this.color,
    this.size = 18.0,
  });

  @override
  Widget build(BuildContext context) {
    final stroke = color ??
        (selected ? AppColors.onAccent : AppColors.subtitleText);
    return SizedBox(
      width: size,
      height: size * 0.72,
      child: CustomPaint(
        painter: _EqFilterShapePainter(shape: shape, color: stroke),
      ),
    );
  }
}

class _EqFilterShapePainter extends CustomPainter {
  final EqFilterShape shape;
  final Color color;

  const _EqFilterShapePainter({required this.shape, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final midY = h * 0.56;
    final topY = h * 0.16;
    final botY = h * 0.88;

    // Subtle 0 dB reference line
    canvas.drawLine(
      Offset(1.0, midY),
      Offset(w - 1.0, midY),
      Paint()
        ..color = color.withValues(alpha: 0.22)
        ..strokeWidth = 0.8,
    );

    final path = Path();
    switch (shape) {
      case EqFilterShape.bell:
        path
          ..moveTo(1, midY)
          ..cubicTo(w * 0.30, midY, w * 0.32, topY, w * 0.50, topY)
          ..cubicTo(w * 0.68, topY, w * 0.70, midY, w - 1, midY);
        break;
      case EqFilterShape.lowShelf:
        path
          ..moveTo(1, topY + 1)
          ..lineTo(w * 0.36, topY + 1)
          ..cubicTo(w * 0.52, topY + 1, w * 0.52, midY, w * 0.68, midY)
          ..lineTo(w - 1, midY);
        break;
      case EqFilterShape.highShelf:
        path
          ..moveTo(1, midY)
          ..lineTo(w * 0.32, midY)
          ..cubicTo(w * 0.48, midY, w * 0.48, topY + 1, w * 0.64, topY + 1)
          ..lineTo(w - 1, topY + 1);
        break;
      case EqFilterShape.highPass:
        path
          ..moveTo(1, botY)
          ..quadraticBezierTo(w * 0.32, botY, w * 0.44, midY - 1.5)
          ..quadraticBezierTo(w * 0.52, midY - 2.5, w * 0.65, midY)
          ..lineTo(w - 1, midY);
        break;
      case EqFilterShape.lowPass:
        path
          ..moveTo(1, midY)
          ..lineTo(w * 0.35, midY)
          ..quadraticBezierTo(w * 0.48, midY - 2.5, w * 0.56, midY - 1.5)
          ..quadraticBezierTo(w * 0.68, botY, w - 1, botY);
        break;
      case EqFilterShape.bandPass:
        path
          ..moveTo(1, botY)
          ..cubicTo(w * 0.28, botY, w * 0.34, topY, w * 0.50, topY)
          ..cubicTo(w * 0.66, topY, w * 0.72, botY, w - 1, botY);
        break;
      case EqFilterShape.notch:
        path
          ..moveTo(1, midY - 2)
          ..lineTo(w * 0.34, midY - 2)
          ..lineTo(w * 0.50, botY)
          ..lineTo(w * 0.66, midY - 2)
          ..lineTo(w - 1, midY - 2);
        break;
      case EqFilterShape.allPass:
        // Phase-shift S glyph over flat magnitude
        path
          ..moveTo(1, midY)
          ..lineTo(w - 1, midY);
        canvas.drawCircle(
          Offset(w * 0.5, midY),
          h * 0.28,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.35,
        );
        break;
      case EqFilterShape.tiltShelf:
        path
          ..moveTo(1, botY - 1)
          ..lineTo(w * 0.24, botY - 1)
          ..lineTo(w * 0.76, topY + 1)
          ..lineTo(w - 1, topY + 1);
        break;
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.55
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _EqFilterShapePainter old) =>
      old.shape != shape || old.color != color;
}
