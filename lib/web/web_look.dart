import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../widgets/glyphs.dart';

/// The website's look: the app's Liquid Glass palette, with the few web-only
/// surfaces (fields, the sheet, row hovers) from the website design.
@immutable
class WebLook {
  const WebLook({
    required this.bg,
    required this.line,
    required this.field,
    required this.fieldLine,
    required this.btnLine,
    required this.hover,
    required this.sheet,
    required this.scrim,
    required this.glassTop,
    required this.glassMid,
    required this.glassBottom,
    required this.rim,
    required this.shadow,
    required this.lens,
    required this.lensShadow,
    required this.heroTop,
    required this.heroBottom,
    required this.heroRim,
    required this.heroShadow,
    required this.orbs,
  });

  final Color bg;
  final Color line;
  final Color field;
  final Color fieldLine;
  final Color btnLine;
  final Color hover;
  final Color sheet;
  final Color scrim;
  final Color glassTop;
  final Color glassMid;
  final Color glassBottom;
  final Color rim;
  final Color shadow;
  final Color lens;
  final Color lensShadow;
  final Color heroTop;
  final Color heroBottom;
  final Color heroRim;
  final Color heroShadow;

  /// The four soft colour fields behind every page.
  final List<Orb> orbs;

  static const light = WebLook(
    bg: Color(0xFFF1EEFF),
    line: Color(0x1F2B188C),
    field: Color(0xD1FFFFFF),
    fieldLine: Color(0x292B188C),
    btnLine: Color(0x212B188C),
    hover: Color(0x125039E0),
    sheet: Color(0xF0FAF9FF),
    scrim: Color(0x421E1446),
    glassTop: Color(0xC7FFFFFF),
    glassMid: Color(0x80FFFFFF),
    glassBottom: Color(0x9EFFFFFF),
    rim: Color(0xE6FFFFFF),
    shadow: Color(0x1A2B188C),
    lens: Color(0xF0FFFFFF),
    lensShadow: Color(0x242B188C),
    heroTop: Color(0xF22C2648),
    heroBottom: Color(0xEB121118),
    heroRim: Color(0x33FFFFFF),
    heroShadow: Color(0x3D151419),
    orbs: [
      Orb(Color(0x459C8CFF), Alignment(1, -1), .58, .72),
      Orb(Color(0x33D4F54A), Alignment(-1, .24), .46, .62),
      Orb(Color(0x308EDCFF), Alignment(-.24, -.92), .44, .60),
      Orb(Color(0x40FF9ACB), Alignment(.84, 1), .56, .66),
    ],
  );

  static const dark = WebLook(
    bg: Color(0xFF0E0C17),
    line: Color(0x24C4BAFF),
    field: Color(0x8C0E0C18),
    fieldLine: Color(0x3DC4BAFF),
    btnLine: Color(0x33C4BAFF),
    hover: Color(0x17BEB4FF),
    sheet: Color(0xF51B1829),
    scrim: Color(0x99000000),
    glassTop: Color(0x2BB0A4FF),
    glassMid: Color(0x17968AEB),
    glassBottom: Color(0x21AA9EFA),
    rim: Color(0x38C4BAFF),
    shadow: Color(0x6B000000),
    lens: Color(0x38BEB4FF),
    lensShadow: Color(0x4D000000),
    heroTop: Color(0xEB6551D6),
    heroBottom: Color(0xE03A2A92),
    heroRim: Color(0x4DC4BAFF),
    heroShadow: Color(0x4D2D1696),
    orbs: [
      Orb(Color(0x575B3CFF), Alignment(1, -1), .58, .72),
      Orb(Color(0x1A8DB31A), Alignment(-1, .24), .46, .62),
      Orb(Color(0x291F6FFF), Alignment(-.24, -.92), .44, .60),
      Orb(Color(0x3DD42A78), Alignment(.84, 1), .56, .66),
    ],
  );
}

/// One soft colour field: an ellipse [rx] by [ry] (as parts of the page's
/// width and height) centred at [at], fading to nothing at its edge.
@immutable
class Orb {
  const Orb(this.color, this.at, this.rx, this.ry);
  final Color color;
  final Alignment at;
  final double rx;
  final double ry;
}

extension WebLookX on BuildContext {
  WebLook get web => Theme.of(this).brightness == Brightness.dark ? WebLook.dark : WebLook.light;
}

/// Acid, the one loud colour: dark text on it in both themes.
const kAcid = Color(0xFFD4F54A);
const kAcidInk = Color(0xFF151419);

/// Text on the hero glass.
const kOnHero = Colors.white;
const kOnHeroSoft = Color(0xDBFFFFFF);

// ------------------------------------------------------------- surfaces --

/// Clear glass: a bright-to-clear diagonal fill, a white rim and a soft lift.
BoxDecoration webGlass(BuildContext context, {double radius = 28, bool shadow = true, Color? fill}) {
  final w = context.web;
  return BoxDecoration(
    color: fill,
    gradient: fill != null
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [w.glassTop, w.glassMid, w.glassBottom],
            stops: const [0, .48, 1],
          ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: w.rim),
    boxShadow: shadow ? [BoxShadow(color: w.shadow, blurRadius: 26, offset: const Offset(0, 10))] : null,
  );
}

/// The one hero surface on a screen: ink glass in light, violet in dark.
BoxDecoration webHero(BuildContext context, {double radius = 28}) {
  final w = context.web;
  return BoxDecoration(
    gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [w.heroTop, w.heroBottom]),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: w.heroRim),
    boxShadow: [BoxShadow(color: w.heroShadow, blurRadius: 34, offset: const Offset(0, 14))],
  );
}

/// The selected-state lens.
BoxDecoration webLens(BuildContext context, {double radius = 999}) {
  final w = context.web;
  return BoxDecoration(
    color: w.lens,
    borderRadius: BorderRadius.circular(radius),
    boxShadow: [BoxShadow(color: w.lensShadow, blurRadius: 14, offset: const Offset(0, 4))],
  );
}

/// A quiet well inside a card (details, the session box).
BoxDecoration webWell(BuildContext context, {double radius = 20}) {
  final w = context.web;
  return BoxDecoration(
    color: w.field,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: w.line),
  );
}

/// The page's tinted base and four soft colour fields, drawn as elliptical
/// radial gradients over the whole window.
class WebBackdrop extends StatelessWidget {
  const WebBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final w = context.web;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: ExcludeSemantics(
              child: IgnorePointer(child: CustomPaint(painter: _OrbPainter(w.bg, w.orbs))),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter(this.bg, this.orbs);
  final Color bg;
  final List<Orb> orbs;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    for (final o in orbs) {
      final center = o.at.alongSize(size);
      final rx = size.width * o.rx, ry = size.height * o.ry;
      if (rx <= 0 || ry <= 0) continue;
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.scale(rx, ry);
      canvas.drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = RadialGradient(
            colors: [o.color, o.color.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1)),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_OrbPainter old) => old.bg != bg || old.orbs != orbs;
}

// ---------------------------------------------------------------- type --

/// Instrument Sans at the design's sizes.
TextStyle webText(
  BuildContext context,
  double size, {
  FontWeight weight = FontWeight.w400,
  Color? color,
  double? height,
  double? tracking,
}) => TextStyle(
  fontFamily: 'InstrumentSans',
  fontSize: size,
  fontWeight: weight,
  height: height,
  letterSpacing: tracking == null ? null : size * tracking,
  color: color ?? context.vc.ink,
);

/// Big, tight headings ("Your vault").
TextStyle webHeading(BuildContext context, double size, {Color? color}) =>
    webText(context, size, weight: FontWeight.w700, height: 1.04, tracking: -.0375, color: color);

/// Countdown numerals.
TextStyle webNumber(BuildContext context, double size, {Color? color}) =>
    webText(context, size, weight: FontWeight.w700, height: .95, tracking: -.045, color: color);

/// Small caps label ("ITEM", "KINDS").
TextStyle webEyebrow(BuildContext context) =>
    webText(context, 11.5, weight: FontWeight.w700, height: 1.3, tracking: .07, color: context.vc.inkFaint);

/// A heading whose last word is in brand colour ("Your *vault*").
Text accentTitle(BuildContext context, String text, TextStyle style, {Color? accent, TextAlign? align}) {
  final cut = text.lastIndexOf(' ');
  final head = cut < 0 ? '' : text.substring(0, cut + 1);
  final tail = cut < 0 ? text : text.substring(cut + 1);
  return Text.rich(
    TextSpan(
      children: [
        TextSpan(text: head),
        TextSpan(
          text: tail,
          style: TextStyle(color: accent ?? context.vc.brand),
        ),
      ],
    ),
    style: style,
    textAlign: align,
  );
}

// ------------------------------------------------------------- pieces --

/// "vaulty" with its acid dot. Opens [onTap] when given.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.size = 27, this.onTap});

  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final dot = size * .22;
    final mark = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text('vaulty', style: webText(context, size, weight: FontWeight.w700, height: 1, tracking: -.05)),
        Container(
          width: dot,
          height: dot,
          margin: EdgeInsets.only(left: size * .06, bottom: size * .14),
          decoration: BoxDecoration(
            color: kAcid,
            shape: BoxShape.circle,
            border: Border.all(color: c.ink, width: 1.2),
          ),
        ),
      ],
    );
    if (onTap == null) return Semantics(label: 'Vaulty', excludeSemantics: true, child: mark);
    return Semantics(
      link: true,
      label: 'Vaulty home',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: mark),
      ),
    );
  }
}

enum WebButtonKind {
  /// Ink fill: the main action.
  ink,

  /// Clear glass with a fine line.
  glass,

  /// Deep brand with a glow: "Add".
  brand,

  /// Acid: the one loud call on a hero card.
  acid,

  /// Red text on a line: destructive.
  danger,

  /// Text only.
  ghost,
}

/// The design's pill button.
class WebButton extends StatelessWidget {
  const WebButton({
    super.key,
    required this.label,
    this.icon,
    this.kind = WebButtonKind.ink,
    this.height = 48,
    this.onPressed,
    this.busy = false,
    this.expand = false,
    this.flat = false,
    this.fontSize,
    this.padding,
    this.semanticLabel,
  });

  final String label;
  final G? icon;
  final WebButtonKind kind;
  final double height;
  final VoidCallback? onPressed;
  final bool busy;
  final bool expand;

  /// No shadow (glass buttons inside cards).
  final bool flat;
  final double? fontSize;
  final EdgeInsetsGeometry? padding;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.vc, w = context.web;
    final (Color fg, BoxDecoration deco) = switch (kind) {
      WebButtonKind.ink => (c.onInk, BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(999))),
      WebButtonKind.glass => (
        c.ink,
        webGlass(context, radius: 999, shadow: !flat).copyWith(border: Border.all(color: w.btnLine)),
      ),
      WebButtonKind.brand => (
        Colors.white,
        BoxDecoration(
          color: c.brandDeep,
          borderRadius: BorderRadius.circular(999),
          boxShadow: const [BoxShadow(color: Color(0x473F28C8), blurRadius: 22, offset: Offset(0, 10))],
        ),
      ),
      WebButtonKind.acid => (kAcidInk, BoxDecoration(color: kAcid, borderRadius: BorderRadius.circular(999))),
      WebButtonKind.danger => (
        c.danger,
        BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: w.line),
        ),
      ),
      WebButtonKind.ghost => (c.inkSoft, BoxDecoration(borderRadius: BorderRadius.circular(999))),
    };
    final enabled = onPressed != null && !busy;
    final size = fontSize ?? (height < 46 ? 14.5 : 15);
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy)
          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
        else if (icon != null)
          VIcon(icon!, size: height < 46 ? 18 : 20, color: fg),
        if (busy || icon != null) const SizedBox(width: 9),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: webText(context, size, weight: FontWeight.w600, tracking: -.01, color: fg),
          ),
        ),
      ],
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      excludeSemantics: semanticLabel != null,
      child: Opacity(
        opacity: onPressed == null ? .45 : 1,
        child: Container(
          height: height,
          decoration: deco,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: enabled ? onPressed : null,
              customBorder: const StadiumBorder(),
              hoverColor: kind == WebButtonKind.ink ? Colors.white.withValues(alpha: .08) : w.hover,
              child: Padding(
                padding: padding ?? EdgeInsets.symmetric(horizontal: height < 46 ? 16 : 22),
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A round 44px icon button with a tooltip that doubles as its name.
class WebIconButton extends StatelessWidget {
  const WebIconButton(
    this.glyph, {
    super.key,
    required this.label,
    this.onTap,
    this.size = 44,
    this.iconSize = 19,
    this.color,
    this.glass = false,
  });

  final G glyph;
  final String label;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final Color? color;

  /// A glass circle instead of a bare one.
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final c = context.vc, w = context.web;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: Container(
          width: size,
          height: size,
          decoration: glass
              ? webGlass(context, radius: 999, shadow: false).copyWith(border: Border.all(color: w.btnLine))
              : null,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onTap,
              customBorder: const CircleBorder(),
              hoverColor: w.hover,
              child: Center(
                child: VIcon(glyph, size: iconSize, color: color ?? (onTap == null ? c.inkFaint : c.inkSoft)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small rounded label ("In 12 days").
class WebTag extends StatelessWidget {
  const WebTag(this.text, {super.key, this.fg, this.bg, this.icon, this.big = false});

  final String text;
  final Color? fg;
  final Color? bg;
  final G? icon;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final color = fg ?? c.ink;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: big ? 13 : 10, vertical: big ? 7 : 5),
      decoration: BoxDecoration(color: bg ?? c.sunken, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[VIcon(icon!, size: 14, color: color, stroke: 2), const SizedBox(width: 5)],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: webText(context, big ? 13.5 : 12.5, weight: FontWeight.w600, height: 1.2, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// A keyboard key hint.
class Kbd extends StatelessWidget {
  const Kbd(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(7),
      border: Border.all(color: context.web.fieldLine),
    ),
    child: Text(text, style: context.type.mono(12.5, context.vc.inkFaint)),
  );
}

/// The label above a field.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: webText(context, 13.5, weight: FontWeight.w600, color: context.vc.inkSoft),
    ),
  );
}

/// The design's field: white-ish fill, a fine line, 16px corners.
InputDecoration webField(BuildContext context, {String? hint, double radius = 16, EdgeInsets? padding}) {
  final c = context.vc, w = context.web;
  OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(radius),
    borderSide: BorderSide(color: color, width: width),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: webText(context, 15, color: c.inkFaint),
    filled: true,
    fillColor: w.field,
    isDense: true,
    contentPadding: padding ?? const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    border: border(w.fieldLine),
    enabledBorder: border(w.fieldLine),
    focusedBorder: border(c.brand, 2),
  );
}

/// A box with a dashed outline, for places to add photos.
class DashedBox extends StatelessWidget {
  const DashedBox({super.key, required this.child, this.radius = 18});

  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _DashPainter(context.web.fieldLine, radius), child: child);
}

class _DashPainter extends CustomPainter {
  _DashPainter(this.color, this.radius);
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)).deflate(.75);
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 10) {
        canvas.drawPath(metric.extractPath(d, d + 5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color || old.radius != radius;
}

/// Whether the keyboard focus is in a text field, so a typed "/" stays text.
bool typingInAField() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Whether Ctrl (or ⌘ on a Mac) is held.
bool commandHeld() => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
