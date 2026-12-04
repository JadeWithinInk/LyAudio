import 'package:flutter/material.dart';

import 'qing_steel_tokens.dart';

export 'qing_steel_tokens.dart';

class Steel {
  Steel(this.light);
  final bool light;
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
  ThemeData theme() {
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
      fontFamilyFallback: QingSteel.sans.skip(1).toList(),
      visualDensity: VisualDensity.adaptivePlatformDensity,
      tooltipTheme: TooltipThemeData(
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
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

TextStyle mono(
  BuildContext c, {
  double size = 13,
  Color? color,
  FontWeight weight = FontWeight.w400,
}) => TextStyle(
  fontFamily: QingSteel.mono.first,
  fontFamilyFallback: [...QingSteel.mono.skip(1), ...QingSteel.sans],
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

class DataRowItem extends StatelessWidget {
  const DataRowItem(this.label, this.value, {super.key, this.numeric = false});
  final String label, value;
  final bool numeric;
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: Steel.of(c).muted)),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: numeric ? mono(c) : const TextStyle(fontSize: 13),
          ),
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
