// Generated from JadeWithinInk/qing-steel@5287bd998022483ba87e2002df9126efea0baecb by scripts/sync-qing-steel.py.
import 'dart:ui';

typedef QingSteelPalette = ({
  Color primary,
  Color onPrimary,
  Color primaryContainer,
  Color onPrimaryContainer,
  Color secondary,
  Color onSecondary,
  Color secondaryContainer,
  Color onSecondaryContainer,
  Color tertiary,
  Color onTertiary,
  Color tertiaryContainer,
  Color onTertiaryContainer,
  Color surface,
  Color surfaceDim,
  Color surfaceBright,
  Color surfaceLowest,
  Color surfaceLow,
  Color surfaceMid,
  Color surfaceHigh,
  Color surfaceHighest,
  Color onSurface,
  Color onSurfaceVariant,
  Color outline,
  Color outlineVariant,
  Color inverseSurface,
  Color inverseOnSurface,
  Color ok,
  Color ng,
  Color onNg,
  Color ngContainer,
  Color onNgContainer,
  Color warn,
  Color fault,
});

abstract final class QingSteel {
  static const seed = Color(0xff0f819e);
  static const QingSteelPalette light = (
    primary: Color(0xff006782),
    onPrimary: Color(0xffffffff),
    primaryContainer: Color(0xffb9ebff),
    onPrimaryContainer: Color(0xff001f29),
    secondary: Color(0xff4b626b),
    onSecondary: Color(0xffffffff),
    secondaryContainer: Color(0xffcee6ef),
    onSecondaryContainer: Color(0xff071e25),
    tertiary: Color(0xff765a2b),
    onTertiary: Color(0xffffffff),
    tertiaryContainer: Color(0xffffddb0),
    onTertiaryContainer: Color(0xff271900),
    surface: Color(0xfff5fafd),
    surfaceDim: Color(0xffd6dbde),
    surfaceBright: Color(0xffffffff),
    surfaceLowest: Color(0xffffffff),
    surfaceLow: Color(0xffeff4f7),
    surfaceMid: Color(0xffe9eef1),
    surfaceHigh: Color(0xffe3e8eb),
    surfaceHighest: Color(0xffdde3e6),
    onSurface: Color(0xff171c1f),
    onSurfaceVariant: Color(0xff40484d),
    outline: Color(0xff70787d),
    outlineVariant: Color(0xffbfc8cd),
    inverseSurface: Color(0xff2c3135),
    inverseOnSurface: Color(0xffeef1f4),
    ok: Color(0xff157a47),
    ng: Color(0xffc62828),
    onNg: Color(0xffffffff),
    ngContainer: Color(0xffffdad6),
    onNgContainer: Color(0xff410002),
    warn: Color(0xff7a5300),
    fault: Color(0xff7b2da0),
  );
  static const QingSteelPalette dark = (
    primary: Color(0xff7fd4f0),
    onPrimary: Color(0xff00363f),
    primaryContainer: Color(0xff004e63),
    onPrimaryContainer: Color(0xffb9ebff),
    secondary: Color(0xffb3cad3),
    onSecondary: Color(0xff1d333b),
    secondaryContainer: Color(0xff344a52),
    onSecondaryContainer: Color(0xffd2e5ec),
    tertiary: Color(0xffe8c38f),
    onTertiary: Color(0xff412d00),
    tertiaryContainer: Color(0xff5b4315),
    onTertiaryContainer: Color(0xffffe2b8),
    surface: Color(0xff0f1417),
    surfaceDim: Color(0xff0b1013),
    surfaceBright: Color(0xff353a3e),
    surfaceLowest: Color(0xff0a0e11),
    surfaceLow: Color(0xff171c1f),
    surfaceMid: Color(0xff1b2124),
    surfaceHigh: Color(0xff262b2f),
    surfaceHighest: Color(0xff30363a),
    onSurface: Color(0xffdee3e7),
    onSurfaceVariant: Color(0xffb3bfc6),
    outline: Color(0xff83909a),
    outlineVariant: Color(0xff3a4750),
    inverseSurface: Color(0xffdee3e7),
    inverseOnSurface: Color(0xff2c3135),
    ok: Color(0xff5ee19a),
    ng: Color(0xffff5c5c),
    onNg: Color(0xff4a0000),
    ngContainer: Color(0xff6b1414),
    onNgContainer: Color(0xffffdad6),
    warn: Color(0xffffc247),
    fault: Color(0xffe08cff),
  );
  static const radiusSm = 8.0;
  static const radiusMd = 12.0;
  static const radiusLg = 16.0;
  static const radiusXl = 28.0;
  static const radiusFull = 999.0;
  static const sizeCtlH = 36.0;
  static const sizeSidebarW = 220.0;
  static const sizeSidebarWRail = 72.0;
  static const sizePagePad = 20.0;
  static const sizePanelGap = 16.0;
  static const sizeRowH = 44.0;
  static const sans = <String>[
    'Noto Sans SC',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'PingFang SC',
    'Source Han Sans SC',
    'system-ui',
    '-apple-system',
    'sans-serif',
  ];
  static const mono = <String>[
    'IBM Plex Mono',
    'Cascadia Mono',
    'JetBrains Mono',
    'SFMono-Regular',
    'Menlo',
    'Consolas',
    'Noto Sans Mono',
    'monospace',
  ];
}
