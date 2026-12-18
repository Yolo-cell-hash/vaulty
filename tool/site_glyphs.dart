// A few Vaulty Glyphs (lib/widgets/glyphs.dart) as inline SVG for the website,
// drawn from the same coordinates on the same 24-unit grid. The stroke width,
// caps and joins come from site.css (.g). Pages use them as {{g:name}}.
import 'dart:math' as math;

String _n(double v) {
  final s = v.toStringAsFixed(2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

String _line(double x1, double y1, double x2, double y2) => '<path d="M${_n(x1)} ${_n(y1)}L${_n(x2)} ${_n(y2)}"/>';

String _circle(double x, double y, double r) => '<circle cx="${_n(x)}" cy="${_n(y)}" r="${_n(r)}"/>';

String _dot(double x, double y, [double r = 1.25]) =>
    '<circle class="dot" fill="currentColor" stroke="none" cx="${_n(x)}" cy="${_n(y)}" r="${_n(r)}"/>';

String _rrect(double l, double t, double r, double b, double rad) =>
    '<rect x="${_n(l)}" y="${_n(t)}" width="${_n(r - l)}" height="${_n(b - t)}" rx="${_n(rad)}"/>';

String _path(String d) => '<path d="$d"/>';

/// A circular arc like Canvas.drawArc: angles in radians, clockwise positive.
String _arc(double cx, double cy, double r, double start, double sweep) {
  final end = start + sweep;
  final x1 = cx + r * math.cos(start), y1 = cy + r * math.sin(start);
  final x2 = cx + r * math.cos(end), y2 = cy + r * math.sin(end);
  final large = sweep.abs() > math.pi ? 1 : 0;
  final dir = sweep > 0 ? 1 : 0;
  return _path('M${_n(x1)} ${_n(y1)}A${_n(r)} ${_n(r)} 0 $large $dir ${_n(x2)} ${_n(y2)}');
}

String _arrowArc(double cx, double cy, double r, double startDeg, double sweepDeg) {
  final start = startDeg * math.pi / 180, sweep = sweepDeg * math.pi / 180;
  final end = start + sweep;
  final tx = cx + r * math.cos(end), ty = cy + r * math.sin(end);
  final dir = sweep > 0 ? 1.0 : -1.0;
  final gx = -math.sin(end) * dir, gy = math.cos(end) * dir;
  final nx = math.cos(end), ny = math.sin(end);
  const len = 3.2;
  return _arc(cx, cy, r, start, sweep) +
      _line(tx, ty, tx - gx * len + nx * len * .8, ty - gy * len + ny * len * .8) +
      _line(tx, ty, tx - gx * len - nx * len * .8, ty - gy * len - ny * len * .8);
}

String _corners(double inset, double len, double rad) {
  final a = inset, b = 24 - inset;
  final out = StringBuffer();
  for (final (x, y, sx, sy) in [(a, a, 1.0, 1.0), (b, a, -1.0, 1.0), (a, b, 1.0, -1.0), (b, b, -1.0, -1.0)]) {
    out.write(
      _path(
        'M${_n(x)} ${_n(y + sy * len)}L${_n(x)} ${_n(y + sy * rad)}'
        'Q${_n(x)} ${_n(y)} ${_n(x + sx * rad)} ${_n(y)}L${_n(x + sx * len)} ${_n(y)}',
      ),
    );
  }
  return out.toString();
}

/// The cake's candle flame, the one filled shape.
const _flame = '<path class="dot" fill="currentColor" stroke="none" d="M12 3.6Q13.7 5.6 12 6.9Q10.3 5.6 12 3.6Z"/>';

final Map<String, String Function()> _glyphs = {
  'vault': () =>
      _rrect(3.5, 3.5, 20.5, 19, 4.5) +
      _circle(12, 11.25, 3.4) +
      _dot(12, 11.25, 1.05) +
      _line(7.5, 19, 7.5, 21) +
      _line(16.5, 19, 16.5, 21),
  'radar': () =>
      _circle(12, 12, 8.75) +
      _arc(12, 12, 4.8, -math.pi * .9, math.pi * 1.2) +
      _line(12, 12, 17.6, 6.4) +
      _dot(12, 12, 1.4),
  'lock': () =>
      _rrect(5, 10.5, 19, 20.5, 3) +
      _path('M8 10.5L8 8C8 5.4 9.7 3.8 12 3.8C14.3 3.8 16 5.4 16 8L16 10.5') +
      _dot(12, 14.6, 1.4) +
      _line(12, 15.4, 12, 17.3),
  'shield': () =>
      _path('M12 3.4L19.2 6.3L19.2 11.4C19.2 15.8 16.2 19 12 20.6C7.8 19 4.8 15.8 4.8 11.4L4.8 6.3Z') +
      _path('M9 12L11.2 14.2L15.2 10'),
  'scan': () => _corners(3.5, 4.5, 2.5) + _circle(12, 12, 3.4),
  'document': () =>
      _rrect(2.75, 5, 21.25, 19, 3.5) +
      _circle(8.5, 10.6, 1.9) +
      _path('M5.6 16Q8.5 12.8 11.4 16') +
      _line(14, 10, 18.5, 10) +
      _line(14, 13.5, 17, 13.5),
  'repeat': () => _arrowArc(12, 12, 7, 200, 125) + _arrowArc(12, 12, 7, 20, 125),
  'clock': () => _circle(12, 12, 8.6) + _path('M12 7.4L12 12L15 14'),
  'cake': () =>
      _path('M5.2 20L5.2 14.2Q5.2 12 7.4 12L16.6 12Q18.8 12 18.8 14.2L18.8 20') +
      _line(3.8, 20, 20.2, 20) +
      _path('M5.2 15.6Q7.5 17.4 9.7 15.6Q12 13.8 14.3 15.6Q16.5 17.4 18.8 15.6') +
      _line(12, 12, 12, 8.6) +
      _flame,
  'warning': () =>
      _path('M10.3 4.9Q12 2.2 13.7 4.9L20.6 16.9Q22.1 19.6 19 19.6L5 19.6Q1.9 19.6 3.4 16.9Z') +
      _line(12, 9.4, 12, 13.4) +
      _dot(12, 16.3, 1.15),
  'check': () => _path('M5 12.6L9.7 17.2L19 7.4'),
  // Drawn as in the app's glyphs, for the redesigned pages.
  'phone': () => _rrect(6.8, 3, 17.2, 21, 3) + _line(10.6, 17.8, 13.4, 17.8),
  'key': () => _circle(8, 15.6, 4.1) + _path('M10.9 12.7L19.6 4M16.6 7L19 9.4M14.3 9.3L16.2 11.2'),
  'leave': () => _path('M13.5 4H7.5Q5 4 5 6.5V17.5Q5 20 7.5 20H13.5') + _path('M10.5 12H20M16 8L20 12L16 16'),
  'monitor': () => _rrect(3, 4.5, 21, 16.5, 3) + _path('M12 16.5V20M8 20H16'),
  'person': () => _circle(12, 8.5, 3.4) + _path('M5.5 19.5C5.5 15.3 9.08 14.3 12 14.3C14.92 14.3 18.5 15.3 18.5 19.5'),
  'eye': () =>
      _path('M2.5 12C5 7.2 8.3 5.2 12 5.2C15.7 5.2 19 7.2 21.5 12C19 16.8 15.7 18.8 12 18.8C8.3 18.8 5 16.8 2.5 12Z') +
      _circle(12, 12, 3),
  'copy': () => _rrect(8.5, 8.5, 20, 20, 3) + _path('M15.5 8.5V6.5Q15.5 4 13 4H6.5Q4 4 4 6.5V13Q4 15.5 6.5 15.5H8.5'),
  'search': () => _circle(10.75, 10.75, 6.5) + _line(15.6, 15.6, 20, 20),
  'plus': () => _path('M12 5V19M5 12H19'),
  'sparkle': () =>
      _path('M11 5C11.66 10.85 12.65 11.84 18.5 12.5C12.65 13.16 11.66 14.15 11 20C10.34 14.15 9.35 13.16 3.5 12.5'
          'C9.35 11.84 10.34 10.85 11 5Z') +
      _path('M18.5 3C18.72 4.95 19.05 5.28 21 5.5C19.05 5.72 18.72 6.05 18.5 8C18.28 6.05 17.95 5.72 16 5.5'
          'C17.95 5.28 18.28 4.95 18.5 3Z'),
  'ruler': () =>
      '<g transform="translate(12 12) rotate(-45)">${_rrect(-9.5, -3.6, 9.5, 3.6, 1.8)}'
      '${_path('M-6.3 -3.6V-.6M-2.9 -3.6V-1.6M.5 -3.6V-.6M3.9 -3.6V-1.6')}</g>',
  'trash': () =>
      _path('M4 6.8H20') +
      _path('M9 6.8V5.2Q9 4 10.2 4H13.8Q15 4 15 5.2V6.8') +
      _path('M6 6.8L6.9 18.6Q7.1 20 8.5 20H15.5Q16.9 20 17.1 18.6L18 6.8') +
      _path('M10.2 10.5V16.2M13.8 10.5V16.2'),
};

/// The names pages may use.
Iterable<String> get glyphNames => _glyphs.keys;

/// One glyph as an inline, decorative SVG.
String glyphSvg(String name) {
  final draw = _glyphs[name];
  if (draw == null) throw ArgumentError('No glyph "$name" for the website. Add it to tool/site_glyphs.dart.');
  // The stroke is set here too, so a glyph still draws as a line if the
  // stylesheet doesn't load.
  return '<svg class="g" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" '
      'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">${draw()}</svg>';
}
