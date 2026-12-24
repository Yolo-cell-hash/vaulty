import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/glass.dart';

/// Vaulty design tokens ("Liquid Glass", see DESIGN.md).
///
/// Clear glass floats over soft colour fields; ink carries the text and the
/// primary actions, violet marks brand moments and lime is the sharp accent.
/// Status colours are only used for countdowns.
@immutable
class VaultyColors extends ThemeExtension<VaultyColors> {
  const VaultyColors({
    required this.bg,
    required this.surface,
    required this.sunken,
    required this.line,
    required this.ink,
    required this.inkSoft,
    required this.inkFaint,
    required this.onInk,
    required this.brand,
    required this.brandSoft,
    required this.brandDeep,
    required this.acid,
    required this.danger,
    required this.dangerSoft,
    required this.warn,
    required this.warnSoft,
    required this.ok,
    required this.okSoft,
    required this.ochre,
    required this.rose,
    required this.teal,
    required this.slate,
    required this.mascot,
    required this.mascotShade,
    required this.glassTop,
    required this.glassMid,
    required this.glassBottom,
    required this.glassRim,
    required this.glassShadow,
    required this.lens,
    required this.heroTop,
    required this.heroBottom,
    required this.heroRim,
    required this.orbLilac,
    required this.orbLime,
    required this.orbSky,
    required this.orbPink,
  });

  /// Page background ("paper").
  final Color bg;

  /// Raised surfaces: sheets, cards, inputs.
  final Color surface;

  /// Recessed fills: segmented controls, chips, skeletons.
  final Color sunken;

  /// Hairline separators and outlines.
  final Color line;

  /// Primary text and the dominant UI colour (nav capsule, primary buttons).
  final Color ink;
  final Color inkSoft;
  final Color inkFaint;

  /// Text/icons placed on [ink].
  final Color onInk;

  /// Vault violet: brand moments, links, selection.
  final Color brand;
  final Color brandSoft;

  /// Filled brand surfaces with white on them (switch track, add button).
  /// Darker than [brand] in dark mode, where brand is a light lavender.
  final Color brandDeep;

  /// Lime: the one loud accent. Active dots, streaks, "new". Tiny doses.
  final Color acid;

  final Color danger;
  final Color dangerSoft;
  final Color warn;
  final Color warnSoft;
  final Color ok;
  final Color okSoft;

  /// Category hues (used as glyph + small dot colour, never as big fills).
  final Color ochre;
  final Color rose;
  final Color teal;
  final Color slate;

  final Color mascot;
  final Color mascotShade;

  /// Liquid Glass: the three-stop fill of a clear glass surface (top-left,
  /// middle, bottom-right), its bright rim and its soft lift shadow.
  final Color glassTop;
  final Color glassMid;
  final Color glassBottom;
  final Color glassRim;
  final Color glassShadow;

  /// The near-solid "lens" that marks what's selected (tab, focused field).
  final Color lens;

  /// The one hero surface per screen: ink glass in light, violet glass in dark.
  final Color heroTop;
  final Color heroBottom;
  final Color heroRim;

  /// The soft colour fields the glass floats over (see `GlassBackdrop`).
  final Color orbLilac;
  final Color orbLime;
  final Color orbSky;
  final Color orbPink;

  // Text tokens (ink, inkSoft, inkFaint, status and category colours) are
  // tuned to at least 4.5:1 on bg, surface and sunken, on glass cards, and on
  // the brightest point of each background orb; status colours also on their
  // soft fills (WCAG AA). The orbs are kept faint partly so this holds. Check
  // again when changing any text token or orb.
  static const light = VaultyColors(
    bg: Color(0xFFF1EEFF),
    surface: Color(0xFFFFFFFF),
    sunken: Color(0xFFECE9F8),
    line: Color(0xFFDCD7EC),
    ink: Color(0xFF151419),
    inkSoft: Color(0xFF45424D),
    inkFaint: Color(0xFF56525E),
    onInk: Color(0xFFF6F4EF),
    brand: Color(0xFF5039E0),
    brandSoft: Color(0xFFEBE8FF),
    brandDeep: Color(0xFF5039E0),
    acid: Color(0xFFD4F54A),
    danger: Color(0xFFB5222C),
    dangerSoft: Color(0xFFFBE9E9),
    warn: Color(0xFF86510A),
    warnSoft: Color(0xFFFAF0DE),
    ok: Color(0xFF216B49),
    okSoft: Color(0xFFE3F3EA),
    ochre: Color(0xFF805310),
    rose: Color(0xFFAC2B51),
    teal: Color(0xFF146A63),
    slate: Color(0xFF505868),
    mascot: Color(0xFF9D89FF),
    mascotShade: Color(0xFF7760F2),
    glassTop: Color(0xB8FFFFFF),
    glassMid: Color(0x66FFFFFF),
    glassBottom: Color(0x85FFFFFF),
    glassRim: Color(0xC7FFFFFF),
    glassShadow: Color(0x1A2B188C),
    lens: Color(0xEBFFFFFF),
    heroTop: Color(0xEB2C2648),
    heroBottom: Color(0xDB121118),
    heroRim: Color(0x33FFFFFF),
    orbLilac: Color(0x389C8CFF),
    orbLime: Color(0x36D4F54A),
    orbSky: Color(0x2B8EDCFF),
    orbPink: Color(0x3DFF9ACB),
  );

  static const dark = VaultyColors(
    bg: Color(0xFF09080F),
    surface: Color(0xFF17161F),
    sunken: Color(0xFF1F1D29),
    line: Color(0xFF2E2B3A),
    ink: Color(0xFFF3F1EC),
    inkSoft: Color(0xFFBDB9C6),
    inkFaint: Color(0xFFA9A5B3),
    onInk: Color(0xFF111114),
    brand: Color(0xFFA99DFF),
    brandSoft: Color(0xFF231F3F),
    brandDeep: Color(0xFF6450DD),
    acid: Color(0xFFD4F54A),
    danger: Color(0xFFFF7A7F),
    dangerSoft: Color(0xFF34181B),
    warn: Color(0xFFF2A93B),
    warnSoft: Color(0xFF33260F),
    ok: Color(0xFF4CC38A),
    okSoft: Color(0xFF12291E),
    ochre: Color(0xFFE0A54A),
    rose: Color(0xFFF58BA9),
    teal: Color(0xFF45C2B6),
    slate: Color(0xFFAAB2C2),
    mascot: Color(0xFF9D89FF),
    mascotShade: Color(0xFF7760F2),
    glassTop: Color(0x2EFFFFFF),
    glassMid: Color(0x0FFFFFFF),
    glassBottom: Color(0x1CFFFFFF),
    glassRim: Color(0x33FFFFFF),
    glassShadow: Color(0x6B000000),
    lens: Color(0x33FFFFFF),
    heroTop: Color(0xB85F4CC9),
    heroBottom: Color(0xA2312284),
    heroRim: Color(0x53BEB4F8),
    orbLilac: Color(0x3D5B3CFF),
    orbLime: Color(0x198DB31A),
    orbSky: Color(0x211F6FFF),
    orbPink: Color(0x3BD42A78),
  );

  /// The accent on an [ink] surface, such as a message and its "Undo". Lime
  /// can't be read on the light one the dark theme has (#110).
  Color get onInkAccent => ink.computeLuminance() > .5 ? brandDeep : acid;

  @override
  VaultyColors copyWith() => this;

  @override
  VaultyColors lerp(ThemeExtension<VaultyColors>? other, double t) {
    if (other is! VaultyColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return VaultyColors(
      bg: l(bg, other.bg),
      surface: l(surface, other.surface),
      sunken: l(sunken, other.sunken),
      line: l(line, other.line),
      ink: l(ink, other.ink),
      inkSoft: l(inkSoft, other.inkSoft),
      inkFaint: l(inkFaint, other.inkFaint),
      onInk: l(onInk, other.onInk),
      brand: l(brand, other.brand),
      brandSoft: l(brandSoft, other.brandSoft),
      brandDeep: l(brandDeep, other.brandDeep),
      acid: l(acid, other.acid),
      danger: l(danger, other.danger),
      dangerSoft: l(dangerSoft, other.dangerSoft),
      warn: l(warn, other.warn),
      warnSoft: l(warnSoft, other.warnSoft),
      ok: l(ok, other.ok),
      okSoft: l(okSoft, other.okSoft),
      ochre: l(ochre, other.ochre),
      rose: l(rose, other.rose),
      teal: l(teal, other.teal),
      slate: l(slate, other.slate),
      mascot: l(mascot, other.mascot),
      mascotShade: l(mascotShade, other.mascotShade),
      glassTop: l(glassTop, other.glassTop),
      glassMid: l(glassMid, other.glassMid),
      glassBottom: l(glassBottom, other.glassBottom),
      glassRim: l(glassRim, other.glassRim),
      glassShadow: l(glassShadow, other.glassShadow),
      lens: l(lens, other.lens),
      heroTop: l(heroTop, other.heroTop),
      heroBottom: l(heroBottom, other.heroBottom),
      heroRim: l(heroRim, other.heroRim),
      orbLilac: l(orbLilac, other.orbLilac),
      orbLime: l(orbLime, other.orbLime),
      orbSky: l(orbSky, other.orbSky),
      orbPink: l(orbPink, other.orbPink),
    );
  }
}

const _sans = 'InstrumentSans';
const _mono = 'DMMono';

/// The type scale. Two families, each with one job:
/// sans = everything (heavy and tightly tracked for display and numerals),
/// mono = data you'd copy (codes, sizes, prices). The serif is kept only for
/// the mascot's moments and nothing else.
class VType {
  const VType(this.c);
  final VaultyColors c;

  /// Screen hero lines ("Good morning, Sam").
  TextStyle get display => TextStyle(
    fontFamily: _sans,
    fontSize: 40,
    fontWeight: FontWeight.w700,
    height: 1.04,
    letterSpacing: -1.5,
    color: c.ink,
  );

  /// Detail titles, sheet titles.
  TextStyle get headline => TextStyle(
    fontFamily: _sans,
    fontSize: 28,
    fontWeight: FontWeight.w700,
    height: 1.1,
    letterSpacing: -.9,
    color: c.ink,
  );

  /// Countdown numerals.
  TextStyle numeral(double size, [Color? color]) => TextStyle(
    fontFamily: _sans,
    fontSize: size,
    fontWeight: FontWeight.w700,
    height: .95,
    letterSpacing: -size * .045,
    color: color ?? c.ink,
  );

  /// The one emphasised word inside a headline, in brand colour.
  TextStyle get accent => TextStyle(fontFamily: _sans, fontWeight: FontWeight.w700, color: c.brand);

  /// Section titles.
  TextStyle get title => TextStyle(
    fontFamily: _sans,
    fontSize: 20,
    fontWeight: FontWeight.w700,
    height: 1.2,
    letterSpacing: -.5,
    color: c.ink,
  );

  /// Row / card titles.
  TextStyle get item => TextStyle(
    fontFamily: _sans,
    fontSize: 15.5,
    fontWeight: FontWeight.w600,
    height: 1.3,
    letterSpacing: -.1,
    color: c.ink,
  );

  TextStyle get body => TextStyle(fontFamily: _sans, fontSize: 15, height: 1.45, color: c.ink);
  TextStyle get bodySoft => TextStyle(fontFamily: _sans, fontSize: 14.5, height: 1.45, color: c.inkSoft);
  TextStyle get caption => TextStyle(fontFamily: _sans, fontSize: 12.5, height: 1.35, color: c.inkSoft);

  /// Small caps label above content ("POLICY NUMBER", "THIS WEEK").
  TextStyle get eyebrow => TextStyle(
    fontFamily: _sans,
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: .9,
    height: 1.2,
    color: c.inkFaint,
  );

  TextStyle get button =>
      const TextStyle(fontFamily: _sans, fontSize: 15.5, fontWeight: FontWeight.w600, letterSpacing: -.1);

  /// Copyable data.
  TextStyle mono([double size = 15, Color? color]) =>
      TextStyle(fontFamily: _mono, fontSize: size, fontWeight: FontWeight.w500, height: 1.2, color: color ?? c.ink);
}

extension VaultyThemeX on BuildContext {
  VaultyColors get vc => Theme.of(this).extension<VaultyColors>()!;
  VType get type => VType(vc);
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  /// True on iOS, where system pieces (dialogs, pickers, menus, sheets) take
  /// the platform's own form. The brand layer looks the same everywhere.
  bool get isCupertino => Theme.of(this).platform == TargetPlatform.iOS;

  /// Space each side of the page column: none on a phone, and enough on a
  /// wider window (tablet, unfolded foldable, ChromeOS) to centre a
  /// [Space.column]-wide column, so the phone layout keeps its proportions.
  double get pageInset {
    final width = MediaQuery.sizeOf(this).width;
    return width > Space.column ? (width - Space.column) / 2 : 0;
  }

  /// [pageInset] as padding. Scroll views add it to their own padding so
  /// they still scroll from anywhere in the window; fixed layouts and pinned
  /// bars pad by it. Paper and app bars keep running edge to edge.
  EdgeInsets get pageInsets => EdgeInsets.symmetric(horizontal: pageInset);
}

/// Spacing & radius scale. Stick to these.
class Space {
  static const xs = 4.0, s = 8.0, m = 12.0, l = 16.0, xl = 24.0, xxl = 32.0, page = 20.0;

  /// Widest the page column gets, gutters included. Sheets and the nav
  /// capsule keep to it too.
  static const column = 600.0;
}

class Radii {
  static const s = 12.0, m = 16.0, l = 22.0, xl = 28.0;
}

class AppTheme {
  static ThemeData build(Brightness brightness) {
    final c = brightness == Brightness.dark ? VaultyColors.dark : VaultyColors.light;
    final t = VType(c);
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final scheme = ColorScheme.fromSeed(
      seedColor: c.brand,
      brightness: brightness,
      primary: c.brand,
      onPrimary: Colors.white,
      surface: c.surface,
      onSurface: c.ink,
      error: c.danger,
    );
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: _sans,
      // Transparent: every page sits on a GlassBackdrop, added by the page
      // transition below, so the glass has colour to float over.
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: c.bg,
      splashFactory: NoSplash.splashFactory,
      highlightColor: c.ink.withValues(alpha: .04),
      dividerColor: c.line,
      extensions: [c],
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(bodyColor: c.ink, displayColor: c.ink, fontFamily: _sans),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: c.brand,
        selectionColor: c.brand.withValues(alpha: .25),
        selectionHandleColor: c.brand,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        foregroundColor: c.ink,
        titleTextStyle: t.item,
        systemOverlayStyle: brightness == Brightness.dark
            ? SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent)
            : SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.lens,
        hintStyle: t.body.copyWith(color: c.inkFaint),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.l),
          borderSide: BorderSide(color: c.glassRim),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.l),
          borderSide: BorderSide(color: c.glassRim),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.l),
          borderSide: BorderSide(color: c.brand, width: 1.6),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: c.ink,
        elevation: 0,
        contentTextStyle: t.item.copyWith(color: c.onInk, fontSize: 14.5),
        actionTextColor: c.onInkAccent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.l)),
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 104),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        // Frosted, near-solid: sheets sit over content, not over the colour fields.
        backgroundColor: brightness == Brightness.dark ? const Color(0xF5191724) : const Color(0xF7F8F6FF),
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        // iOS: the system grabber (tertiary label, 36x5) and its lighter dim.
        dragHandleColor: !ios
            ? c.line
            : (brightness == Brightness.dark ? const Color(0x4DEBEBF5) : const Color(0x4D3C3C43)),
        dragHandleSize: Size(36, ios ? 5 : 4),
        modalBarrierColor: !ios
            ? null
            : (brightness == Brightness.dark ? const Color(0x7A000000) : const Color(0x33000000)),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(36))),
        // Lines up with the page column on wide windows.
        constraints: const BoxConstraints(maxWidth: Space.column),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: t.headline.copyWith(fontSize: 26),
        contentTextStyle: t.bodySoft,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all(Colors.white),
        // On is a deep violet in both themes. Ink would be near-white in dark
        // mode, leaving a white thumb on a white track.
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.brandDeep : c.line),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        headerBackgroundColor: c.ink,
        headerForegroundColor: c.onInk,
        dayStyle: t.body,
        todayBorder: BorderSide(color: c.brand),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        textStyle: t.body,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.l),
          side: BorderSide(color: c.line),
        ),
        elevation: 0,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: c.ink, linearTrackColor: c.sunken),
      // The iOS slide everywhere, with each page on its own GlassBackdrop so a
      // sliding page is opaque and the one beneath never shows through.
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {for (final p in TargetPlatform.values) p: const GlassPageTransitionsBuilder()},
      ),
    );
  }
}
