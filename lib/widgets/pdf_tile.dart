import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'common.dart';
import 'glyphs.dart';

/// A PDF among an item's files: a page and its name, never its contents.
/// Nothing is read or downloaded to draw it.
class PdfTile extends StatelessWidget {
  const PdfTile({super.key, required this.name, required this.onTap, this.width = 140});

  final String? name;
  final VoidCallback? onTap;
  final double width;

  /// File names rarely have spaces. Lets them break after a _ or - instead of
  /// in the middle of ".pdf".
  static String _wrapping(String name) => name.replaceAllMapped(RegExp('[_-]+'), (m) => '${m[0]}\u200B');

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final small = width < 120;
    return Pressable(
      onTap: onTap,
      semanticLabel: name == null ? 'PDF' : 'PDF, $name',
      child: Container(
        width: width,
        padding: EdgeInsets.all(small ? 10 : 14),
        decoration: BoxDecoration(color: c.sunken, borderRadius: BorderRadius.circular(Radii.m)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            VIcon(G.file, size: small ? 24 : 28, color: c.inkSoft),
            const Spacer(),
            Text(
              _wrapping(name ?? 'PDF'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.type.caption.copyWith(color: c.ink, fontSize: small ? 11.5 : null, height: 1.25),
            ),
          ],
        ),
      ),
    );
  }
}
