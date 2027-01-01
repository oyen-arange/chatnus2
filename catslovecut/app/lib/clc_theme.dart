// CatsLoveCut's neon design system: dark and light share the same acid-lime accent,
// hard hairline borders and restrained glow. Only the home, AI and settings surfaces use it;
// the editor keeps Alight Motion's own dark palette.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'am_color_picker.dart' show AmPref;
import 'am_ui.dart' show AmSlidePageTransitionsBuilder;

/// The colours of one CatsLoveCut theme.
@immutable
class ClcColors extends ThemeExtension<ClcColors> {
  const ClcColors({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceAlt,
    required this.border,
    required this.borderStrong,
    required this.ink,
    required this.muted,
    required this.faint,
    required this.acid,
    required this.acidInk,
    required this.hot,
    required this.danger,
    required this.nav,
    required this.shadow,
    required this.halo,
    required this.grid,
  });

  final Brightness brightness;
  final Color bg;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceAlt;
  final Color border;
  final Color borderStrong;
  final Color ink;
  final Color muted;
  final Color faint;

  /// The signature neon lime. Used for actions, focus and active states, never as a wash.
  final Color acid;
  final Color acidInk;

  /// A restrained warm accent for small highlights.
  final Color hot;
  final Color danger;
  final Color nav;
  final Color shadow;
  final Color halo;
  final Color grid;

  bool get isDark => brightness == Brightness.dark;

  static const dark = ClcColors(
    brightness: Brightness.dark,
    bg: Color(0xff070A08),
    surface: Color(0xff0D120F),
    surfaceRaised: Color(0xff131A15),
    surfaceAlt: Color(0xff18211A),
    border: Color(0xff222D25),
    borderStrong: Color(0xff39493C),
    ink: Color(0xffF2F7ED),
    muted: Color(0xff98A69C),
    faint: Color(0xff6B796F),
    acid: Color(0xffC8FF3D),
    acidInk: Color(0xff0B1104),
    hot: Color(0xffff8a65),
    danger: Color(0xffff5c72),
    nav: Color(0xff0D120F),
    shadow: Color(0xb3000000),
    halo: Color(0x5cC8FF3D),
    grid: Color(0x0dffffff),
  );

  static const light = ClcColors(
    brightness: Brightness.light,
    bg: Color(0xffF1F4E8),
    surface: Color(0xffFCFDF7),
    surfaceRaised: Color(0xffffffff),
    surfaceAlt: Color(0xffE7EDDC),
    border: Color(0xffD1DBC5),
    borderStrong: Color(0xffA7B699),
    ink: Color(0xff10160F),
    muted: Color(0xff59675C),
    faint: Color(0xff7D8B80),
    acid: Color(0xffB4F000),
    acidInk: Color(0xff0D1300),
    hot: Color(0xffe64a6d),
    danger: Color(0xffd92d4b),
    nav: Color(0xffFCFDF7),
    shadow: Color(0x24101810),
    halo: Color(0x66B4F000),
    grid: Color(0x140E1A10),
  );

  @override
  ClcColors copyWith({
    Brightness? brightness,
    Color? bg,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceAlt,
    Color? border,
    Color? borderStrong,
    Color? ink,
    Color? muted,
    Color? faint,
    Color? acid,
    Color? acidInk,
    Color? hot,
    Color? danger,
    Color? nav,
    Color? shadow,
    Color? halo,
    Color? grid,
  }) => ClcColors(
    brightness: brightness ?? this.brightness,
    bg: bg ?? this.bg,
    surface: surface ?? this.surface,
    surfaceRaised: surfaceRaised ?? this.surfaceRaised,
    surfaceAlt: surfaceAlt ?? this.surfaceAlt,
    border: border ?? this.border,
    borderStrong: borderStrong ?? this.borderStrong,
    ink: ink ?? this.ink,
    muted: muted ?? this.muted,
    faint: faint ?? this.faint,
    acid: acid ?? this.acid,
    acidInk: acidInk ?? this.acidInk,
    hot: hot ?? this.hot,
    danger: danger ?? this.danger,
    nav: nav ?? this.nav,
    shadow: shadow ?? this.shadow,
    halo: halo ?? this.halo,
    grid: grid ?? this.grid,
  );

  @override
  ClcColors lerp(ThemeExtension<ClcColors>? other, double t) {
    if (other is! ClcColors) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return ClcColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      bg: c(bg, other.bg),
      surface: c(surface, other.surface),
      surfaceRaised: c(surfaceRaised, other.surfaceRaised),
      surfaceAlt: c(surfaceAlt, other.surfaceAlt),
      border: c(border, other.border),
      borderStrong: c(borderStrong, other.borderStrong),
      ink: c(ink, other.ink),
      muted: c(muted, other.muted),
      faint: c(faint, other.faint),
      acid: c(acid, other.acid),
      acidInk: c(acidInk, other.acidInk),
      hot: c(hot, other.hot),
      danger: c(danger, other.danger),
      nav: c(nav, other.nav),
      shadow: c(shadow, other.shadow),
      halo: c(halo, other.halo),
      grid: c(grid, other.grid),
    );
  }
}

extension ClcBuildContext on BuildContext {
  /// The active CatsLoveCut colours; falls back to the dark palette outside a themed route.
  ClcColors get clc =>
      Theme.of(this).extension<ClcColors>() ?? ClcColors.dark;
  bool get isDarkTheme => Theme.of(this).brightness == Brightness.dark;
}

/// Builds the Material theme around [ClcColors].
ThemeData clcThemeData(ClcColors c) {
  final brightness = c.brightness;
  final scheme =
      ColorScheme.fromSeed(seedColor: c.acid, brightness: brightness).copyWith(
        primary: c.acid,
        onPrimary: c.acidInk,
        secondary: c.ink,
        onSecondary: c.bg,
        error: c.danger,
        onError: Colors.white,
        surface: c.surface,
        onSurface: c.ink,
        outline: c.border,
        outlineVariant: c.borderStrong,
        surfaceContainerLowest: c.bg,
        surfaceContainerLow: c.surface,
        surfaceContainer: c.surfaceRaised,
        surfaceContainerHigh: c.surfaceRaised,
        surfaceContainerHighest: c.surfaceAlt,
        shadow: c.shadow,
      );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: 'SpaceGrotesk',
    colorScheme: scheme,
    scaffoldBackgroundColor: c.bg,
    canvasColor: c.surface,
    dividerColor: c.border,
    splashColor: c.acid.withValues(alpha: 0.12),
    highlightColor: Colors.transparent,
    hoverColor: c.acid.withValues(alpha: 0.06),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: AmSlidePageTransitionsBuilder(),
        TargetPlatform.iOS: AmSlidePageTransitionsBuilder(),
        TargetPlatform.macOS: AmSlidePageTransitionsBuilder(),
        TargetPlatform.windows: AmSlidePageTransitionsBuilder(),
        TargetPlatform.linux: AmSlidePageTransitionsBuilder(),
      },
    ),
    extensions: [c],
  );
  final rounded = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(16),
    side: BorderSide(color: c.border),
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      fontFamily: 'SpaceGrotesk',
      bodyColor: c.ink,
      displayColor: c.ink,
    ),
    iconTheme: IconThemeData(color: c.ink, size: 22),
    dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      shape: rounded,
      titleTextStyle: TextStyle(
        fontFamily: 'SpaceGrotesk',
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: c.ink,
      ),
      contentTextStyle: TextStyle(
        fontFamily: 'SpaceGrotesk',
        fontSize: 15,
        height: 1.45,
        color: c.muted,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.ink,
      contentTextStyle: TextStyle(
        fontFamily: 'SpaceGrotesk',
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: c.bg,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: c.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.border),
      ),
      textStyle: TextStyle(
        fontFamily: 'SpaceGrotesk',
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: c.ink,
      ),
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.bg,
      hintStyle: TextStyle(color: c.faint, fontSize: 14),
      labelStyle: TextStyle(color: c.muted, fontSize: 14),
      floatingLabelStyle: TextStyle(color: c.muted, fontSize: 13),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.acid, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.danger, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.acid,
        foregroundColor: c.acidInk,
        disabledBackgroundColor: c.surfaceAlt,
        disabledForegroundColor: c.faint,
        minimumSize: const Size(64, 50),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(
          fontFamily: 'SpaceGrotesk',
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.ink,
        textStyle: const TextStyle(
          fontFamily: 'SpaceGrotesk',
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.ink,
        side: BorderSide(color: c.borderStrong),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.acid,
      linearTrackColor: c.surfaceAlt,
      circularTrackColor: c.surfaceAlt,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.ink,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: TextStyle(
        fontFamily: 'SpaceGrotesk',
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: c.bg,
      ),
    ),
  );
}

ThemeData clcDarkTheme() => clcThemeData(ClcColors.dark);
ThemeData clcLightTheme() => clcThemeData(ClcColors.light);

// ---- Theme preference

final _darkPref = AmPref('neon_dark_theme', true);

/// The theme of the home, AI and settings screens. Defaults to dark.
final clcThemeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);

bool get clcDark => clcThemeMode.value != ThemeMode.light;

Future<void> loadClcTheme() async {
  try {
    await _darkPref.ready;
    clcThemeMode.value = _darkPref.value ? ThemeMode.dark : ThemeMode.light;
  } catch (_) {
    clcThemeMode.value = ThemeMode.dark;
  }
}

/// Switches the theme and remembers the choice on this device.
void setClcThemeMode(ThemeMode mode) {
  clcThemeMode.value = mode;
  _darkPref.set(mode != ThemeMode.light);
}

/// Currently active palette outside a widget tree (for status bar colours).
ClcColors get clcActiveColors => clcDark ? ClcColors.dark : ClcColors.light;

/// The class for the active theme, or [override] when given.
ClcColors clcColorsFor({Brightness? override}) {
  if (override != null) {
    return override == Brightness.light ? ClcColors.light : ClcColors.dark;
  }
  return clcActiveColors;
}

/// Small "Ai" brand mark where the i-dot is a star (used for AI Studio).
class AiStarMark extends StatelessWidget {
  const AiStarMark({super.key, this.size = 18, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.clc.acid;
    final textStyle = TextStyle(
      fontFamily: 'SpaceGrotesk',
      fontSize: size,
      fontWeight: FontWeight.w800,
      height: 1.0,
      color: c,
      letterSpacing: -0.2,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('A', style: textStyle),
        SizedBox(width: size * 0.04),
        Stack(
          clipBehavior: Clip.none,
          children: [
            Padding(
              padding: EdgeInsets.only(top: size * 0.18),
              child: Text('ı', style: textStyle),
            ),
            Positioned(
              top: -size * 0.02,
              left: -size * 0.06,
              right: -size * 0.06,
              child: Icon(Icons.auto_awesome, size: size * 0.46, color: c),
            ),
          ],
        ),
      ],
    );
  }
}


/// The transparent CatsLoveCut mark: white on dark, black on light, with a neon halo behind it.
/// [monoNeon] switches the halo to black/white for a monochrome neon look.
class ClcLogo extends StatelessWidget {
  const ClcLogo({
    super.key,
    this.size = 32,
    this.glow = true,
    this.tint,
    this.monoNeon = false,
  });

  final double size;
  final bool glow;
  final Color? tint;
  final bool monoNeon;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final mark = tint ?? c.ink;
    final halo = monoNeon ? c.ink : c.acid;
    // Drawn as a decoration, not an Image widget: the mark is a texture, not content, so it
    // should not show up in image finders or acquire image semantics of its own.
    Widget layer(Color color) => DecoratedBox(
      decoration: BoxDecoration(
        image: DecorationImage(
          image: const AssetImage('assets/images/catslovecut_mark.png'),
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
          colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
        ),
      ),
      child: SizedBox.square(dimension: size),
    );
    return Semantics(
      label: 'CatsLoveCut',
      image: true,
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (glow)
              ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: size * 0.10,
                  sigmaY: size * 0.10,
                ),
                child: Opacity(
                  opacity: c.isDark ? 0.85 : 0.55,
                  child: layer(halo),
                ),
              ),
            layer(mark),
          ],
        ),
      ),
    );
  }
}

/// Mark plus wordmark, used in the top bar and drawer.
class ClcBrand extends StatelessWidget {
  const ClcBrand({
    super.key,
    this.logoSize = 32,
    this.fontSize = 20,
    this.monoNeon = false,
  });

  final double logoSize, fontSize;
  final bool monoNeon;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClcLogo(size: logoSize, monoNeon: monoNeon),
        SizedBox(width: logoSize * 0.18),
        Flexible(
          child: Text(
            'CatsLoveCut',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'SpaceGrotesk',
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              height: 1.1,
              color: c.ink,
              shadows: monoNeon
                  ? [
                      Shadow(
                        color: c.ink.withValues(alpha: c.isDark ? 0.55 : 0.25),
                        blurRadius: 14,
                      ),
                    ]
                  : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// A tiny uppercase section label with wide tracking, used sparingly.
class ClcEyebrow extends StatelessWidget {
  const ClcEyebrow(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: TextStyle(
      fontFamily: 'SpaceGrotesk',
      fontSize: 10.5,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.5,
      height: 1.2,
      color: color ?? context.clc.muted,
    ),
  );
}

/// Subtle engineering grid drawn behind the home and AI pages. Kept faint so it reads as
/// texture on a screen, not decoration.
class ClcGridBackground extends StatelessWidget {
  const ClcGridBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return CustomPaint(
      painter: _GridPainter(c.grid, c.isDark ? 28 : 26),
      child: child,
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter(this.color, this.step);

  final Color color;
  final double step;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 0.6;
    for (var x = step * 0.5; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    }
    for (var y = step * 0.5; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) =>
      old.color != color || old.step != step;
}
