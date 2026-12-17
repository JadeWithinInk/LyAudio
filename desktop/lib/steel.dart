import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'qing_steel_tokens.dart';

export 'qing_steel_tokens.dart';

class Steel {
  Steel._(this.light);
  factory Steel(bool light) => light ? _bright : _dim;
  static final _dim = Steel._(false), _bright = Steel._(true);
  final bool light;
  late final ThemeData _theme = _buildTheme();
  ThemeData theme() => _theme;
  QingSteelPalette get palette => light ? QingSteel.light : QingSteel.dark;
  Color get surface => palette.surface;
  Color get low => palette.surfaceLow;
  Color get mid => palette.surfaceMid;
  Color get high => palette.surfaceHigh;
  Color get high2 => palette.surfaceHighest;
  Color get ink => palette.onSurface;
  Color get muted => palette.onSurfaceVariant;
  Color get outline => palette.outline;
  Color get line => palette.outlineVariant;
  Color get cyan => palette.primary;
  Color get onCyan => palette.onPrimary;
  Color get selected => palette.primaryContainer;
  Color get onSelected => palette.onPrimaryContainer;
  Color get ok => palette.ok;
  Color get warn => palette.warn;
  Color get fault => palette.fault;
  Color get ng => palette.ng;
  static Steel of(BuildContext c) =>
      Steel(Theme.of(c).brightness == Brightness.light);
  ThemeData _buildTheme() {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: QingSteel.seed,
          brightness: light ? Brightness.light : Brightness.dark,
        ).copyWith(
          primary: cyan,
          onPrimary: onCyan,
          primaryContainer: selected,
          onPrimaryContainer: onSelected,
          surface: surface,
          onSurface: ink,
          onSurfaceVariant: muted,
          outline: outline,
          outlineVariant: line,
          surfaceContainerLow: low,
          surfaceContainer: mid,
          surfaceContainerHigh: high,
          surfaceContainerHighest: high2,
          secondary: palette.secondary,
          onSecondary: palette.onSecondary,
          secondaryContainer: palette.secondaryContainer,
          onSecondaryContainer: palette.onSecondaryContainer,
          tertiary: palette.tertiary,
          onTertiary: palette.onTertiary,
          tertiaryContainer: palette.tertiaryContainer,
          onTertiaryContainer: palette.onTertiaryContainer,
          surfaceDim: palette.surfaceDim,
          surfaceBright: palette.surfaceBright,
          surfaceContainerLowest: palette.surfaceLowest,
          inverseSurface: palette.inverseSurface,
          onInverseSurface: palette.inverseOnSurface,
          error: ng,
          onError: palette.onNg,
          errorContainer: palette.ngContainer,
          onErrorContainer: palette.onNgContainer,
        );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: surface,
      fontFamily: QingSteel.sans.first,
      fontFamilyFallback: _sansFallback,
      visualDensity: VisualDensity.adaptivePlatformDensity,
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: mid,
        surfaceTintColor: Colors.transparent,
        indicatorColor: selected,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected) ? onSelected : muted,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final active = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? ink : muted,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surface,
        indicatorColor: selected,
        selectedIconTheme: IconThemeData(color: onSelected),
        unselectedIconTheme: IconThemeData(color: muted),
        selectedLabelTextStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        unselectedLabelTextStyle: TextStyle(fontSize: 12, color: muted),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? selected
                : Colors.transparent,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? onSelected : muted,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: line)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: mid,
        helperMaxLines: 2,
        errorMaxLines: 2,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(QingSteel.radiusSm),
          borderSide: BorderSide(color: line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(QingSteel.radiusSm),
          borderSide: BorderSide(color: line),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(QingSteel.radiusMd),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 400),
        decoration: BoxDecoration(
          color: high,
          borderRadius: BorderRadius.circular(QingSteel.radiusSm),
        ),
        textStyle: TextStyle(color: ink, fontSize: 12),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: high,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(QingSteel.radiusLg),
        ),
      ),
      dividerColor: line,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(52, QingSteel.sizeCtlH),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          textStyle: TextStyle(
            fontFamily: QingSteel.sans.first,
            fontFamilyFallback: _sansFallback,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

final _sansFallback = QingSteel.sans.skip(1).toList();
final _monoFallback = [...QingSteel.mono.skip(1), ...QingSteel.sans];

TextStyle mono(
  BuildContext c, {
  double size = 13,
  Color? color,
  FontWeight weight = FontWeight.w400,
}) => TextStyle(
  fontFamily: QingSteel.mono.first,
  fontFamilyFallback: _monoFallback,
  fontFeatures: const [FontFeature.tabularFigures()],
  fontSize: size,
  color: color ?? Steel.of(c).ink,
  fontWeight: weight,
);

class SteelCard extends StatelessWidget {
  const SteelCard({
    super.key,
    required this.child,
    this.inset = QingSteel.sizePagePad,
    this.level = 1,
    this.large = false,
  });
  final Widget child;
  final double inset;
  final int level;
  final bool large;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(inset),
      decoration: BoxDecoration(
        color: level == 1 ? s.low : s.mid,
        borderRadius: BorderRadius.circular(
          large ? QingSteel.radiusXl : QingSteel.radiusLg,
        ),
      ),
      child: child,
    );
  }
}

class Heading extends StatelessWidget {
  const Heading(this.text, {super.key, this.icon});
  final String text;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (icon != null) ...[
        Icon(icon, size: 18, color: Steel.of(context).cyan),
        const SizedBox(width: 9),
      ],
      Expanded(
        child: Text(
          text,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

class StatusDot extends StatelessWidget {
  const StatusDot(this.color, {super.key, this.size = 8, this.live = false});
  final Color color;
  final double size;
  final bool live;
  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 200),
    width: size * 2,
    height: size * 2,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color.withValues(alpha: live ? .22 : 0),
    ),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: size,
      height: size,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    ),
  );
}

class FlowArrow extends StatelessWidget {
  const FlowArrow({super.key, required this.active});
  final bool active;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return CustomPaint(
      size: const Size(double.infinity, 16),
      painter: _FlowPainter(active ? s.cyan : s.outline, active),
    );
  }
}

class _FlowPainter extends CustomPainter {
  const _FlowPainter(this.color, this.solid);
  final Color color;
  final bool solid;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = solid ? 1.6 : 1.2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final y = size.height / 2, tip = size.width - 1;
    if (solid) {
      canvas.drawLine(Offset(0, y), Offset(tip, y), paint);
    } else {
      for (var x = 0.0; x < tip - 6; x += 8) {
        canvas.drawLine(Offset(x, y), Offset(x + 4, y), paint);
      }
    }
    canvas.drawLine(Offset(tip - 5, y - 4.5), Offset(tip, y), paint);
    canvas.drawLine(Offset(tip - 5, y + 4.5), Offset(tip, y), paint);
  }

  @override
  bool shouldRepaint(_FlowPainter old) =>
      old.color != color || old.solid != solid;
}

class Pill extends StatelessWidget {
  const Pill(this.text, this.color, {super.key});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: Steel.of(context).high,
      borderRadius: BorderRadius.circular(QingSteel.radiusFull),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
        const SizedBox(width: 6),
        Text(
          text,
          style: TextStyle(color: Steel.of(context).ink, fontSize: 12),
        ),
      ],
    ),
  );
}

class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.enabled,
  });

  final String label, value;
  final IconData icon;
  final bool enabled;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 14)),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: s.muted, fontSize: 14),
              ),
            ),
            const SizedBox(width: 8),
            Icon(icon, size: 16, color: enabled ? s.muted : s.outline),
          ],
        ),
      ),
    );
  }
}

class ChoiceField<T> extends StatelessWidget {
  const ChoiceField({
    super.key,
    required this.label,
    required this.current,
    required this.selected,
    required this.options,
    required this.onPicked,
    this.icon = Icons.expand_more,
    this.inline = false,
  });
  final String label, current;
  final T selected;
  final Map<T, String> options;
  final void Function(T)? onPicked;
  final IconData icon;
  final bool inline;
  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    final enabled = onPicked != null && options.isNotEmpty;
    final field = LayoutBuilder(
      builder: (c, bounds) => PopupMenuButton<T>(
        enabled: enabled,
        tooltip: inline ? '' : label,
        borderRadius: inline ? BorderRadius.circular(QingSteel.radiusSm) : null,
        position: PopupMenuPosition.under,
        offset: const Offset(0, 4),
        constraints: BoxConstraints.tightFor(width: bounds.maxWidth),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(QingSteel.radiusSm),
          side: BorderSide(color: s.line),
        ),
        onSelected: onPicked,
        itemBuilder: (c) => [
          for (final e in options.entries)
            CheckedPopupMenuItem<T>(
              value: e.key,
              checked: e.key == selected,
              child: Text(e.value),
            ),
        ],
        child: inline
            ? SettingsRow(
                label: label,
                value: current,
                icon: icon,
                enabled: enabled,
              )
            : Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
                decoration: BoxDecoration(
                  color: s.mid,
                  borderRadius: BorderRadius.circular(QingSteel.radiusSm),
                  border: Border.all(color: s.line),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        current,
                        style: TextStyle(
                          fontSize: 13,
                          color: enabled ? s.ink : s.muted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(icon, size: 16, color: s.muted),
                  ],
                ),
              ),
      ),
    );
    if (inline) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: s.muted)),
        const SizedBox(height: 6),
        field,
      ],
    );
  }
}

class LevelMeter extends StatelessWidget {
  const LevelMeter({
    super.key,
    required this.peak,
    required this.segments,
    this.height = 12,
  });
  final double? peak;
  final int segments;
  final double height;

  static const floor = -60.0, warnFrom = -12.0, clipFrom = -3.0;

  static double decibels(double? peak) => peak == null || peak == 0
      ? double.negativeInfinity
      : 20 * math.log(peak) / math.ln10;

  static String readout(double? peak) {
    final db = decibels(peak);
    return peak == null
        ? '—'
        : db.isFinite
        ? db.toStringAsFixed(1)
        : '−∞';
  }

  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    final level = (decibels(peak).clamp(floor, 0) - floor) / -floor;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size(double.infinity, height),
        painter: _LevelPainter(
          filled: (level * segments).round(),
          segments: segments,
          idle: s.high,
          normal: s.cyan,
          warn: s.warn,
          clip: s.ng,
        ),
      ),
    );
  }
}

class _LevelPainter extends CustomPainter {
  const _LevelPainter({
    required this.filled,
    required this.segments,
    required this.idle,
    required this.normal,
    required this.warn,
    required this.clip,
  });
  final int filled, segments;
  final Color idle, normal, warn, clip;
  static const _gap = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final width = (size.width - _gap * (segments - 1)) / segments;
    final step = -LevelMeter.floor / segments;
    final paint = Paint();
    for (var i = 0; i < segments; i++) {
      final from = LevelMeter.floor + i * step;
      paint.color = i >= filled
          ? idle
          : from >= LevelMeter.clipFrom
          ? clip
          : from >= LevelMeter.warnFrom
          ? warn
          : normal;
      canvas.drawRRect(
        RRect.fromLTRBR(
          i * (width + _gap),
          0,
          i * (width + _gap) + width,
          size.height,
          const Radius.circular(2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) =>
      old.filled != filled ||
      old.segments != segments ||
      old.idle != idle ||
      old.normal != normal ||
      old.warn != warn ||
      old.clip != clip;
}

class PageFade extends StatelessWidget {
  const PageFade({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 160),
    switchInCurve: Curves.easeOut,
    switchOutCurve: Curves.easeIn,
    layoutBuilder: (current, previous) =>
        Stack(fit: StackFit.expand, children: [...previous, ?current]),
    child: child,
  );
}
