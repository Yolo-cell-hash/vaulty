import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'common.dart';

/// "Continue with Apple" and "Continue with Google", drawn the way Apple and
/// Google ask, since both require their own button style and logo:
///
/// - Apple: https://developer.apple.com/design/human-interface-guidelines/sign-in-with-apple
///   Black on a light background, white on a dark one; Apple's logo beside
///   the title in the system font.
/// - Google: https://developers.google.com/identity/branding-guidelines
///   Google's colours for light and dark, the full-colour "G" left as it is,
///   and Roboto Medium (bundled, Apache 2.0, see assets/fonts/LICENSE-Roboto.txt).
///
/// Both stay the same size, so neither sign-in looks preferred.
class AppleSignInButton extends StatelessWidget {
  const AppleSignInButton({super.key, required this.onPressed, this.busy = false});

  final VoidCallback? onPressed;
  final bool busy;

  static const label = 'Continue with Apple';

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    final fg = dark ? Colors.black : Colors.white;
    return _BrandButton(
      label: label,
      background: dark ? Colors.white : Colors.black,
      foreground: fg,
      // The system font: SF on iPhone, Roboto on Android.
      textStyle: TextStyle(inherit: false, fontSize: 17, fontWeight: FontWeight.w500, letterSpacing: -.2, color: fg),
      logo: SizedBox(
        width: 17 * 25 / 31,
        height: 17,
        child: CustomPaint(painter: _AppleLogoPainter(fg)),
      ),
      logoGap: 7,
      busy: busy,
      onPressed: onPressed,
    );
  }
}

class GoogleSignInButton extends StatelessWidget {
  const GoogleSignInButton({super.key, required this.onPressed, this.busy = false});

  final VoidCallback? onPressed;
  final bool busy;

  static const label = 'Continue with Google';

  // Google's own colours for the light and dark buttons.
  static const _lightFill = Color(0xFFFFFFFF);
  static const _lightStroke = Color(0xFF747775);
  static const _lightText = Color(0xFF1F1F1F);
  static const _darkFill = Color(0xFF131314);
  static const _darkStroke = Color(0xFF8E918F);
  static const _darkText = Color(0xFFE3E3E3);

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    final fg = dark ? _darkText : _lightText;
    return _BrandButton(
      label: label,
      background: dark ? _darkFill : _lightFill,
      foreground: fg,
      border: dark ? _darkStroke : _lightStroke,
      textStyle: TextStyle(
        inherit: false,
        fontFamily: 'GoogleButtonRoboto',
        fontSize: 16,
        height: 20 / 14,
        fontWeight: FontWeight.w500,
        fontVariations: const [FontVariation('wght', 500)],
        letterSpacing: .25,
        color: fg,
      ),
      logo: const SizedBox.square(dimension: 22, child: CustomPaint(painter: _GoogleLogoPainter())),
      logoGap: 12,
      busy: busy,
      onPressed: onPressed,
    );
  }
}

class _BrandButton extends StatelessWidget {
  const _BrandButton({
    required this.label,
    required this.background,
    required this.foreground,
    required this.textStyle,
    required this.logo,
    required this.logoGap,
    required this.busy,
    required this.onPressed,
    this.border,
  });

  final String label;
  final Color background;
  final Color foreground;
  final Color? border;
  final TextStyle textStyle;
  final Widget logo;
  final double logoGap;
  final bool busy;
  final VoidCallback? onPressed;

  static const height = 52.0;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    return Pressable(
      onTap: enabled ? onPressed : null,
      semanticLabel: label,
      dimWhenDisabled: !busy,
      child: Container(
        // At least [height]; taller when large text needs a second line.
        constraints: const BoxConstraints(minHeight: height),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(height),
          border: border == null ? null : Border.all(color: border!),
        ),
        alignment: Alignment.center,
        child: busy
            ? Spinner(color: foreground)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  logo,
                  SizedBox(width: logoGap),
                  Flexible(
                    child: Text(
                      label,
                      style: textStyle,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Google's full-colour "G", from Google's own g-logo.svg (48 × 48), unchanged.
class _GoogleLogoPainter extends CustomPainter {
  const _GoogleLogoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 48, size.height / 48);
    for (final (color, path) in _parts) {
      canvas.drawPath(path, Paint()..color = color);
    }
  }

  static final _parts = <(Color, Path)>[
    (
      const Color(0xFFEA4335),
      Path()
        ..moveTo(24, 9.5)
        ..cubicTo(27.54, 9.5, 30.71, 10.72, 33.21, 13.1)
        ..lineTo(40.06, 6.25)
        ..cubicTo(35.9, 2.38, 30.47, 0, 24, 0)
        ..cubicTo(14.62, 0, 6.51, 5.38, 2.56, 13.22)
        ..lineTo(10.54, 19.41)
        ..cubicTo(12.43, 13.72, 17.74, 9.5, 24, 9.5)
        ..close(),
    ),
    (
      const Color(0xFF4285F4),
      Path()
        ..moveTo(46.98, 24.55)
        ..cubicTo(46.98, 22.98, 46.83, 21.46, 46.6, 20)
        ..lineTo(24, 20)
        ..lineTo(24, 29.02)
        ..lineTo(36.94, 29.02)
        ..cubicTo(36.36, 31.98, 34.68, 34.5, 32.16, 36.2)
        ..lineTo(39.89, 42.2)
        ..cubicTo(44.4, 38.02, 46.98, 31.84, 46.98, 24.55)
        ..close(),
    ),
    (
      const Color(0xFFFBBC05),
      Path()
        ..moveTo(10.53, 28.59)
        ..cubicTo(10.05, 27.14, 9.77, 25.6, 9.77, 24)
        ..cubicTo(9.77, 22.4, 10.04, 20.86, 10.53, 19.41)
        ..lineTo(2.55, 13.22)
        ..cubicTo(0.92, 16.46, 0, 20.12, 0, 24)
        ..cubicTo(0, 27.88, 0.92, 31.54, 2.56, 34.78)
        ..lineTo(10.53, 28.59)
        ..close(),
    ),
    (
      const Color(0xFF34A853),
      Path()
        ..moveTo(24, 48)
        ..cubicTo(30.48, 48, 35.93, 45.87, 39.89, 42.19)
        ..lineTo(32.16, 36.19)
        ..cubicTo(30.01, 37.64, 27.24, 38.49, 24, 38.49)
        ..cubicTo(17.74, 38.49, 12.43, 34.27, 10.53, 28.58)
        ..lineTo(2.55, 34.77)
        ..cubicTo(6.51, 42.62, 14.62, 48, 24, 48)
        ..close(),
    ),
  ];

  @override
  bool shouldRepaint(_GoogleLogoPainter oldDelegate) => false;
}

/// Apple's logo, scaled to its box.
///
/// Path from the MIT-licensed sign_in_with_apple package
/// (Copyright 2019 sign_in_with_apple authors), itself based on
/// flutter_apple_sign_in (MIT, Copyright (c) 2019 Rody Davis).
class _AppleLogoPainter extends CustomPainter {
  const _AppleLogoPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * .50779, h * .28732)
      ..cubicTo(w * .4593, h * .28732, w * .38424, h * .24241, w * .30519, h * .24404)
      ..cubicTo(w * .2009, h * .24512, w * .10525, h * .29328, w * .05145, h * .36957)
      ..cubicTo(w * -.05683, h * .5227, w * .02355, h * .74888, w * .12916, h * .87333)
      ..cubicTo(w * .18097, h * .93394, w * .24209, h * 1.00211, w * .32313, h * .99995)
      ..cubicTo(w * .40084, h * .99724, w * .43007, h * .95883, w * .52439, h * .95883)
      ..cubicTo(w * .61805, h * .95883, w * .64462, h * .99995, w * .72699, h * .99833)
      ..cubicTo(w * .81069, h * .99724, w * .86383, h * .93664, w * .91498, h * .8755)
      ..cubicTo(w * .97409, h * .80515, w * .99867, h * .73698, w * 1, h * .73319)
      ..cubicTo(w * .99801, h * .73265, w * .83726, h * .68233, w * .83526, h * .53082)
      ..cubicTo(w * .83394, h * .4042, w * .96214, h * .3436, w * .96812, h * .34089)
      ..cubicTo(w * .89505, h * .25378, w * .78279, h * .24404, w * .7436, h * .24187)
      ..cubicTo(w * .6413, h * .23538, w * .55561, h * .28732, w * .50779, h * .28732)
      ..close()
      ..moveTo(w * .68049, h * .15962)
      ..cubicTo(w * .72367, h * .11742, w * .75223, h * .05844, w * .74426, 0)
      ..cubicTo(w * .68249, h * .00216, w * .60809, h * .03355, w * .56359, h * .07575)
      ..cubicTo(w * .52373, h * .11309, w * .48919, h * .17315, w * .49849, h * .23051)
      ..cubicTo(w * .56691, h * .23484, w * .63732, h * .20183, w * .68049, h * .15962)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_AppleLogoPainter oldDelegate) => oldDelegate.color != color;
}
