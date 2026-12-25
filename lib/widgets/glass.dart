import 'dart:ui';

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'glyphs.dart';

// --------------------------------------------------------------- backdrop --

/// The soft colour fields every page floats on: a tinted base and four
/// blurred orbs (lilac, lime, sky, pink). Glass surfaces are translucent, so
/// these are what gives them depth. Drawn as radial gradients, not a blur
/// filter, so it costs next to nothing and never repaints while scrolling.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: ExcludeSemantics(
              child: IgnorePointer(
                child: ColoredBox(
                  color: c.bg,
                  child: LayoutBuilder(
                    builder: (context, box) {
                      // Laid out on a phone-width column so tablets keep the
                      // same composition rather than stretched blobs.
                      final w = box.maxWidth.clamp(320.0, 700.0);
                      final h = box.maxHeight;
                      return Stack(
                        clipBehavior: Clip.hardEdge,
                        children: [
                          _Orb(color: c.orbLilac, size: w * 1.15, left: box.maxWidth - w * .62, top: -w * .5),
                          _Orb(color: c.orbSky, size: w * .85, left: w * .1, top: h * .08),
                          _Orb(color: c.orbLime, size: w * .95, left: -w * .55, top: h * .28),
                          _Orb(color: c.orbPink, size: w * 1.05, left: box.maxWidth - w * .55, top: h * .66),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _Orb extends StatelessWidget {
  const _Orb({required this.color, required this.size, required this.left, required this.top});

  final Color color;
  final double size;
  final double left;
  final double top;

  @override
  Widget build(BuildContext context) => Positioned(
    left: left,
    top: top,
    width: size,
    height: size,
    child: DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            color,
            color.withValues(alpha: color.a * .55),
            color.withValues(alpha: 0),
          ],
          stops: const [0, .45, 1],
        ),
      ),
    ),
  );
}

/// The iOS page slide, with the page on its own [GlassBackdrop] so it's
/// opaque while it moves.
class GlassPageTransitionsBuilder extends PageTransitionsBuilder {
  const GlassPageTransitionsBuilder();

  static const _slide = CupertinoPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _slide.buildTransitions(route, context, animation, secondaryAnimation, GlassBackdrop(child: child));
}

// --------------------------------------------------------------- surfaces --

/// Clear glass: a bright-to-clear diagonal fill, a white rim and a soft lift.
BoxDecoration glassDecoration(BuildContext context, {double radius = Radii.l, bool shadow = true}) {
  final c = context.vc;
  return BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [c.glassTop, c.glassMid, c.glassBottom],
      stops: const [0, .48, 1],
    ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: c.glassRim),
    boxShadow: shadow ? [BoxShadow(color: c.glassShadow, blurRadius: 26, offset: const Offset(0, 10))] : null,
  );
}

/// Glass for round controls (icon buttons, the avatar, the FAB's sibling).
BoxDecoration glassCircle(BuildContext context) {
  final c = context.vc;
  return BoxDecoration(
    shape: BoxShape.circle,
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [c.glassTop, c.glassMid, c.glassBottom],
      stops: const [0, .48, 1],
    ),
    border: Border.all(color: c.glassRim),
    boxShadow: [BoxShadow(color: c.glassShadow, blurRadius: 18, offset: const Offset(0, 6))],
  );
}

/// The one hero surface per screen: ink glass in light, violet glass in dark.
BoxDecoration heroDecoration(BuildContext context, {double radius = Radii.xl}) {
  final c = context.vc;
  return BoxDecoration(
    gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [c.heroTop, c.heroBottom]),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: c.heroRim),
    boxShadow: [
      BoxShadow(
        color: context.isDark ? const Color(0x4D2D1696) : const Color(0x3D151419),
        blurRadius: 34,
        offset: const Offset(0, 14),
      ),
    ],
  );
}

/// The selected-state lens (selected tab, focused segment).
BoxDecoration lensDecoration(BuildContext context, {double radius = 999}) {
  final c = context.vc;
  return BoxDecoration(
    color: c.lens,
    borderRadius: BorderRadius.circular(radius),
    boxShadow: [
      BoxShadow(
        color: context.isDark ? const Color(0x4D000000) : const Color(0x242B188C),
        blurRadius: 14,
        offset: const Offset(0, 4),
      ),
    ],
  );
}

/// Real frosted glass for things that float over scrolling content (the tab
/// bar, sheets' headers): blurs what's behind, then lays clear glass on top.
/// Use sparingly: a backdrop blur is the one costly piece of the look.
class FrostedGlass extends StatelessWidget {
  const FrostedGlass({super.key, required this.child, this.radius = 999, this.padding = EdgeInsets.zero});

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      // The shadow sits outside the clip.
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: context.vc.glassShadow, blurRadius: 30, offset: const Offset(0, 10))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Container(
            padding: padding,
            decoration: glassDecoration(context, radius: radius, shadow: false),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- privacy --

/// The fixed mask shown in place of a hidden value. Always the same width,
/// so it gives away neither the value nor how long it is.
/// Status colours for big numerals, icons and bars on the hero glass, in both
/// themes. At least 3:1 there (large text and graphics); small hero text stays
/// white instead.
const kHeroAlert = Color(0xFFFFB4B8);
const kHeroSoon = Color(0xFFFFD38A);

/// What every hidden value shows, on the phone and the website: the same
/// four spaced dots everywhere, whatever the value's length.
const kMask = '• • • •';

/// Closed eye while values are hidden, open eye while they show. The same
/// control everywhere something can be hidden (home header, a memory's
/// details), so one tap always means "show" or "hide".
class EyeToggle extends StatelessWidget {
  const EyeToggle({super.key, required this.hidden, required this.onTap, this.label, this.size = 44});

  final bool hidden;
  final VoidCallback onTap;

  /// Shown beside the eye ("Show", "Hide") when given; icon-only otherwise.
  final String? label;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final icon = AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      transitionBuilder: (child, a) => ScaleTransition(
        scale: a,
        child: FadeTransition(opacity: a, child: child),
      ),
      child: VIcon(hidden ? G.eyeOff : G.eye, key: ValueKey(hidden), size: size * .45, color: c.ink),
    );
    return Semantics(
      // A plain button, not a switch: the label already says what a tap does.
      // As a switch it was read out as "Hide values, on" while they showed, and
      // as "dimmed" on iOS (#136).
      button: true,
      label: hidden ? 'Show hidden values' : 'Hide values',
      excludeSemantics: true,
      // The gesture detector's own tap is excluded with its semantics.
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: label == null
            ? Container(
                width: size,
                height: size,
                decoration: glassCircle(context),
                alignment: Alignment.center,
                child: icon,
              )
            : Container(
                height: size,
                padding: const EdgeInsets.fromLTRB(12, 0, 16, 0),
                decoration: glassDecoration(context, radius: 999),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    const SizedBox(width: 6),
                    Text(
                      label!,
                      style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// A value that may be hidden: the [kMask] with a closed eye while
/// [hidden], the value itself otherwise. Tapping the mask asks to [onReveal].
class MaskedValue extends StatelessWidget {
  const MaskedValue({
    super.key,
    required this.value,
    required this.hidden,
    required this.style,
    this.onReveal,
    this.maxLines,
  });

  final String value;
  final bool hidden;
  final TextStyle style;
  final VoidCallback? onReveal;

  /// Cuts the shown value off with an ellipsis after this many lines. Null
  /// (the default) wraps it in full: a detail like an IBAN or an address
  /// must be readable end to end. Only compact cards set it.
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    if (!hidden) {
      return Text(value, style: style, maxLines: maxLines, overflow: maxLines == null ? null : TextOverflow.ellipsis);
    }
    final mask = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(kMask, style: style),
        const SizedBox(width: 8),
        VIcon(G.eyeOff, size: (style.fontSize ?? 15) * .9, color: context.vc.inkFaint),
      ],
    );
    return Semantics(
      label: onReveal == null ? 'Hidden' : 'Hidden. Show',
      button: onReveal != null,
      excludeSemantics: true,
      onTap: onReveal,
      child: onReveal == null ? mask : GestureDetector(behavior: HitTestBehavior.opaque, onTap: onReveal, child: mask),
    );
  }
}
