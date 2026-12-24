import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/attachment_store.dart';
import '../services/photo_sync.dart';
import '../state/sync_state.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'glyphs.dart';

/// Decrypts an attachment in memory and shows it. Nothing touches disk.
///
/// A photo with no file here is either on its way from another phone (the
/// next sync brings it) or only in the account, because the photo cache took
/// it off this phone. Being shown is what brings the second kind back: it
/// downloads with a spinner, and offline it waits behind a "cloud off"
/// placeholder that tries again when tapped.
class EncryptedImage extends ConsumerStatefulWidget {
  const EncryptedImage({super.key, required this.attachment, this.fit = BoxFit.cover});

  final Attachment attachment;
  final BoxFit fit;

  @override
  ConsumerState<EncryptedImage> createState() => _EncryptedImageState();
}

enum _Coming {
  /// On its way from another phone; sync brings it.
  fromPhone,

  /// Downloading from the account now.
  fetching,

  /// Couldn't come down: no connection, or the sign-in expired.
  offline,

  /// The account doesn't have it, or it didn't open.
  failed,
}

class _EncryptedImageState extends ConsumerState<EncryptedImage> {
  /// The photo once it came back from the account, for a parent that still
  /// holds the copy with no file (the photo viewer).
  Attachment? _arrived;
  _Coming _coming = _Coming.fromPhone;
  late Future<Uint8List> _bytes;

  Attachment get _shown => _arrived ?? widget.attachment;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _bytes = _read();
    if (_shown.isPending) unawaited(_bringBack());
  }

  Future<Uint8List> _read() =>
      _shown.isPending ? Completer<Uint8List>().future : AttachmentStore.read(_shown, opened: true);

  Future<void> _bringBack() async {
    final fetcher = ref.read(photoFetchProvider);
    final id = widget.attachment.id;
    if (!await fetcher.isInAccount(id)) return;
    if (!mounted || widget.attachment.id != id || !_shown.isPending) return;
    setState(() => _coming = _Coming.fetching);
    final result = await fetcher.fetch(widget.attachment);
    if (!mounted || widget.attachment.id != id) return;
    setState(() {
      switch (result) {
        case PhotoFetch.done:
          _arrived = Attachment(id: id, filePath: AttachmentStore.storedName(id), mimeType: widget.attachment.mimeType);
          _bytes = _read();
        case PhotoFetch.offline || PhotoFetch.denied:
          _coming = _Coming.offline;
        case PhotoFetch.missing || PhotoFetch.unreadable:
          _coming = _Coming.failed;
      }
    });
  }

  @override
  void didUpdateWidget(EncryptedImage old) {
    super.didUpdateWidget(old);
    if (old.attachment.id != widget.attachment.id || old.attachment.filePath != widget.attachment.filePath) {
      _arrived = null;
      _coming = _Coming.fromPhone;
      _start();
    }
  }

  Widget _placeholder({required String label, required Widget child, VoidCallback? onTap}) {
    final box = Semantics(
      label: label,
      button: onTap != null,
      excludeSemantics: true,
      child: ColoredBox(
        color: context.vc.sunken,
        child: Center(child: child),
      ),
    );
    if (onTap == null) return box;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: box);
  }

  void _retry() {
    setState(() => _coming = _Coming.fromPhone);
    unawaited(_bringBack());
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    if (_shown.isPending) {
      return switch (_coming) {
        // Synced from another phone; shows once it has downloaded.
        _Coming.fromPhone => _placeholder(
          label: 'Photo still downloading',
          child: VIcon(G.download, size: 22, color: c.inkFaint),
        ),
        _Coming.fetching => _placeholder(
          label: 'Photo downloading from your account',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              VIcon(G.download, size: 22, color: c.inkFaint),
              const SizedBox(height: 6),
              Spinner(size: 14, color: c.inkSoft),
            ],
          ),
        ),
        _Coming.offline => _placeholder(
          label: 'Photo is in your account. Connect to the internet to see it.',
          onTap: _retry,
          child: VIcon(G.cloudOff, size: 22, color: c.inkFaint),
        ),
        _Coming.failed => _placeholder(
          label: 'This photo couldn’t be loaded. Tap to try again.',
          onTap: _retry,
          child: VIcon(G.image, size: 22, color: c.inkFaint),
        ),
      };
    }
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snap) {
        if (snap.hasData) {
          return Image.memory(snap.data!, fit: widget.fit, gaplessPlayback: true);
        }
        return ColoredBox(
          color: c.sunken,
          child: Center(
            child: snap.hasError ? VIcon(G.image, size: 22, color: c.inkFaint) : Spinner(size: 18, color: c.inkSoft),
          ),
        );
      },
    );
  }
}

/// A photo among an item's files; tapping opens it. A screen reader calls it
/// "Photo 1 of 3", and says so if it hasn't come down yet (#89).
class PhotoTile extends StatelessWidget {
  const PhotoTile({super.key, required this.attachment, required this.width, required this.place});

  final Attachment attachment;
  final double width;

  /// Which of the item's files it is, and how many there are.
  final (int, int) place;

  @override
  Widget build(BuildContext context) {
    final (i, n) = place;
    return Semantics(
      button: true,
      label: n == 1 ? 'Photo' : 'Photo $i of $n',
      child: GestureDetector(
        onTap: () => openImageViewer(context, attachment),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Radii.m),
          child: SizedBox(
            width: width,
            child: EncryptedImage(attachment: attachment),
          ),
        ),
      ),
    );
  }
}

void openImageViewer(BuildContext context, Attachment a) {
  // iOS: the backdrop belongs to the page, so it can fade as the photo is
  // dragged away. Android keeps the route's barrier. From the root, so it
  // fills the screen even when opened inside an editor sheet.
  final ios = context.isCupertino;
  Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      settings: RouteSettings(name: AppScreen.photo.name),
      opaque: false,
      barrierColor: ios ? null : Colors.black87,
      pageBuilder: (context, _, _) => _ImageViewer(attachment: a, dragToDismiss: ios),
      transitionsBuilder: (_, anim, _, child) => FadeTransition(opacity: anim, child: child),
    ),
  );
}

class _ImageViewer extends StatefulWidget {
  const _ImageViewer({required this.attachment, required this.dragToDismiss});

  final Attachment attachment;

  /// Swipe the photo up or down to close it, as in Photos.
  final bool dragToDismiss;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  final _zoom = TransformationController();
  double _dy = 0;
  bool _dragging = false;
  bool _zoomed = false;

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop();

  void _dragEnd(DragEndDetails d) {
    if (_dy.abs() > 110 || (d.primaryVelocity ?? 0).abs() > 900) return _close();
    setState(() {
      _dragging = false;
      _dy = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    // A zoomed photo pans instead.
    final drag = widget.dragToDismiss && !_zoomed;
    final fade = widget.dragToDismiss ? (1 - _dy.abs() / 400).clamp(0.0, 1.0) : 0.0;
    final settle = Duration(milliseconds: _dragging ? 0 : 220);
    return GestureDetector(
      onTap: _close,
      onVerticalDragStart: drag ? (_) => setState(() => _dragging = true) : null,
      onVerticalDragUpdate: drag ? (d) => setState(() => _dy += d.delta.dy) : null,
      onVerticalDragEnd: drag ? _dragEnd : null,
      child: AnimatedContainer(
        duration: settle,
        color: Colors.black.withValues(alpha: .87 * fade),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedContainer(
                    duration: settle,
                    curve: Curves.easeOutCubic,
                    transform: Matrix4.translationValues(0, _dy, 0),
                    child: InteractiveViewer(
                      transformationController: _zoom,
                      maxScale: 5,
                      onInteractionEnd: (_) => setState(() => _zoomed = _zoom.value.getMaxScaleOnAxis() > 1.01),
                      child: Center(
                        child: EncryptedImage(attachment: widget.attachment, fit: BoxFit.contain),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: Semantics(
                    button: true,
                    label: 'Close',
                    child: GestureDetector(
                      onTap: _close,
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle),
                        alignment: Alignment.center,
                        child: const VIcon(G.close, size: 18, color: Colors.white, stroke: 2),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
