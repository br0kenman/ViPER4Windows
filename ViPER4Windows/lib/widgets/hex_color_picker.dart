import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Studio HSV HEX Color Picker with interactive 2D SV square, Hue bar,
/// `#RRGGBB` input, one-click Copy/Paste HEX clipboard buttons, and curated
/// studio swatches.
class HexColorPickerDialog extends StatefulWidget {
  final Color initialColor;
  final String title;
  final ValueChanged<Color> onSelected;

  const HexColorPickerDialog({
    super.key,
    required this.initialColor,
    this.title = 'Color Picker',
    required this.onSelected,
  });

  static Future<void> show(
    BuildContext context, {
    required Color initialColor,
    String title = 'Select Color',
    required ValueChanged<Color> onSelected,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => HexColorPickerDialog(
        initialColor: initialColor,
        title: title,
        onSelected: onSelected,
      ),
    );
  }

  static String colorToHex(Color c) {
    final r = (c.r * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final g = (c.g * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final b = (c.b * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${(r + g + b).toUpperCase()}';
  }

  static Color? parseHex(String raw) {
    var clean = raw.trim().toUpperCase();
    if (clean.startsWith('#')) clean = clean.substring(1);
    if (clean.startsWith('0X')) clean = clean.substring(2);
    if (clean.length == 3) {
      clean = '${clean[0]}${clean[0]}${clean[1]}${clean[1]}${clean[2]}${clean[2]}';
    }
    if (clean.length == 6) {
      final v = int.tryParse(clean, radix: 16);
      if (v != null) return Color(0xFF000000 | v);
    } else if (clean.length == 8) {
      final v = int.tryParse(clean, radix: 16);
      if (v != null) return Color(v);
    }
    return null;
  }

  @override
  State<HexColorPickerDialog> createState() => _HexColorPickerDialogState();
}

class _HexColorPickerDialogState extends State<HexColorPickerDialog> {
  static const List<Color> _swatches = [
    Color(0xFFFFFFFF), // Pure White (default FFT)
    Color(0xFFFF0000), // Blood Red (#FF0000)
    Color(0xFF9BC4E2), // Frost Ice
    Color(0xFF00E5FF), // Electric Cyan
    Color(0xFF818CF8), // Studio Indigo
    Color(0xFFA855F7), // Ultraviolet
    Color(0xFFF43F5E), // Crimson Precision
    Color(0xFFFF9500), // Solar Amber
    Color(0xFF00FF66), // Matrix Emerald
    Color(0xFFFFD700), // Studio Gold
    Color(0xFFFF00AA), // Cyber Magenta
    Color(0xFF000000), // Pure Black (#000000)
  ];

  late HSVColor _hsv;
  late TextEditingController _hexController;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.initialColor);
    _hexController = TextEditingController(
      text: HexColorPickerDialog.colorToHex(widget.initialColor),
    );
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  Color get _currentColor => _hsv.toColor();

  void _updateFromHsv(HSVColor next) {
    setState(() {
      _hsv = next;
      _hexController.text = HexColorPickerDialog.colorToHex(next.toColor());
      _statusMsg = null;
    });
  }

  void _applyHexString(String text) {
    final parsed = HexColorPickerDialog.parseHex(text);
    if (parsed != null) {
      setState(() {
        _hsv = HSVColor.fromColor(parsed);
        _hexController.text = HexColorPickerDialog.colorToHex(parsed);
        _statusMsg = null;
      });
    } else {
      setState(() => _statusMsg = 'Invalid HEX (use #RRGGBB)');
    }
  }

  Future<void> _copyHex() async {
    final hex = HexColorPickerDialog.colorToHex(_currentColor);
    await Clipboard.setData(ClipboardData(text: hex));
    if (mounted) {
      setState(() => _statusMsg = 'Copied $hex');
    }
  }

  Future<void> _pasteHex() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = data?.text ?? '';
    if (raw.trim().isEmpty) return;
    final parsed = HexColorPickerDialog.parseHex(raw);
    if (parsed != null && mounted) {
      setState(() {
        _hsv = HSVColor.fromColor(parsed);
        _hexController.text = HexColorPickerDialog.colorToHex(parsed);
        _statusMsg = 'Pasted ${_hexController.text}';
      });
    } else if (mounted) {
      setState(() => _statusMsg = 'Clipboard is not a valid HEX color');
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _currentColor;
    final r = (current.r * 255.0).round().clamp(0, 255);
    final g = (current.g * 255.0).round().clamp(0, 255);
    final b = (current.b * 255.0).round().clamp(0, 255);

    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 420),
      title: Row(
        children: [
          Icon(FluentIcons.color, size: 16, color: AppColors.accent),
          const SizedBox(width: 8),
          Text(
            widget.title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.enabledText,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 2D Saturation-Value plane + Vertical Hue Slider (Studio HSV layout)
          SizedBox(
            height: 190,
            child: Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      void pickSv(Offset local) {
                        final s = (local.dx / constraints.maxWidth).clamp(0.0, 1.0);
                        final v = (1.0 - local.dy / constraints.maxHeight).clamp(0.0, 1.0);
                        _updateFromHsv(_hsv.withSaturation(s).withValue(v));
                      }

                      return GestureDetector(
                        onPanDown: (d) => pickSv(d.localPosition),
                        onPanUpdate: (d) => pickSv(d.localPosition),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: CustomPaint(
                            size: Size(constraints.maxWidth, constraints.maxHeight),
                            painter: _SvSquarePainter(
                              hue: _hsv.hue,
                              saturation: _hsv.saturation,
                              value: _hsv.value,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 12),
                // Vertical Hue strip
                SizedBox(
                  width: 24,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      void pickHue(Offset local) {
                        final h =
                            (local.dy / constraints.maxHeight).clamp(0.0, 0.999) * 360.0;
                        _updateFromHsv(_hsv.withHue(h));
                      }

                      return GestureDetector(
                        onPanDown: (d) => pickHue(d.localPosition),
                        onPanUpdate: (d) => pickHue(d.localPosition),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: CustomPaint(
                            size: Size(24, constraints.maxHeight),
                            painter: _HueBarPainter(hue: _hsv.hue),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // Old vs New swatch + HEX input + Copy/Paste buttons
          Row(
            children: [
              // Split old / new swatch
              Container(
                width: 48,
                height: 32,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.hairlineHover),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Row(
                    children: [
                      Expanded(child: Container(color: widget.initialColor)),
                      Expanded(child: Container(color: current)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextBox(
                  controller: _hexController,
                  placeholder: '#FFFFFF',
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.enabledText,
                  ),
                  onSubmitted: _applyHexString,
                  onChanged: (v) {
                    final parsed = HexColorPickerDialog.parseHex(v);
                    if (parsed != null) {
                      setState(() {
                        _hsv = HSVColor.fromColor(parsed);
                        _statusMsg = null;
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Copy HEX',
                child: Button(
                  onPressed: _copyHex,
                  child: const Icon(FluentIcons.copy, size: 14),
                ),
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: 'Paste HEX',
                child: Button(
                  onPressed: _pasteHex,
                  child: const Icon(FluentIcons.paste, size: 14),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'RGB: $r, $g, $b',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 11,
                  color: AppColors.subtitleText,
                ),
              ),
              if (_statusMsg != null)
                Text(
                  _statusMsg!,
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.accentSoft,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          // Curated quick swatches
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final swatch in _swatches)
                Builder(
                  builder: (_) {
                    final hex = HexColorPickerDialog.colorToHex(swatch);
                    final isCurrent = hex == HexColorPickerDialog.colorToHex(current);
                    return StudioPressable(
                      semanticLabel: 'Color swatch $hex',
                      selected: isCurrent,
                      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                      onPressed: () => _updateFromHsv(HSVColor.fromColor(swatch)),
                      builder: (context, hovered, pressed, focused) {
                        return Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: swatch,
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: focused || isCurrent
                                  ? AppColors.accent
                                  : Colors.white.withValues(
                                      alpha: hovered ? 0.65 : 0.25,
                                    ),
                              width: isCurrent || focused ? 2 : 1,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
            ],
          ),
        ],
      ),
      actions: [
        Button(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            widget.onSelected(_currentColor);
            Navigator.of(context).pop();
          },
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _SvSquarePainter extends CustomPainter {
  final double hue;
  final double saturation;
  final double value;

  const _SvSquarePainter({
    required this.hue,
    required this.saturation,
    required this.value,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final hueColor = HSVColor.fromAHSV(1.0, hue, 1.0, 1.0).toColor();

    // Base hue + white horizontal gradient
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.white, hueColor],
        ).createShader(rect),
    );
    // Vertical black fade
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );

    // Draggable crosshair ring
    final cx = saturation * size.width;
    final cy = (1.0 - value) * size.height;
    canvas.drawCircle(
      Offset(cx, cy),
      7,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
    canvas.drawCircle(
      Offset(cx, cy),
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
  }

  @override
  bool shouldRepaint(_SvSquarePainter old) =>
      old.hue != hue || old.saturation != saturation || old.value != value;
}

class _HueBarPainter extends CustomPainter {
  final double hue;

  const _HueBarPainter({required this.hue});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFFFF0000),
            Color(0xFFFFFF00),
            Color(0xFF00FF00),
            Color(0xFF00FFFF),
            Color(0xFF0000FF),
            Color(0xFFFF00FF),
            Color(0xFFFF0000),
          ],
        ).createShader(rect),
    );

    final y = (hue / 360.0).clamp(0.0, 1.0) * size.height;
    canvas.drawRect(
      Rect.fromLTWH(0, y - 2.5, size.width, 5),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_HueBarPainter old) => old.hue != hue;
}
