import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';
import '../widgets/common.dart' hide Wordmark;
import '../widgets/glyphs.dart';
import '../widgets/mascot.dart';
import 'vault_view.dart';
import 'viewer_controller.dart';
import 'web_look.dart';

export 'vault_view.dart' show VaultView;

/// The website: a QR code, then the vault, used like on another phone.
class ViewerApp extends StatelessWidget {
  const ViewerApp({super.key, required this.controller});

  final ViewerController controller;

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => AppTheme.build(b).copyWith(scaffoldBackgroundColor: Colors.transparent);
    return MaterialApp(
      title: 'Vaulty',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      builder: (context, child) => WebBackdrop(child: child!),
      home: ViewerHome(controller: controller),
    );
  }
}

class ViewerHome extends StatefulWidget {
  const ViewerHome({super.key, required this.controller});

  final ViewerController controller;

  @override
  State<ViewerHome> createState() => _ViewerHomeState();
}

class _ViewerHomeState extends State<ViewerHome> {
  ViewerController get controller => widget.controller;
  late bool _open = controller.state is ViewerOpen;

  @override
  void initState() {
    super.initState();
    controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(ViewerHome old) {
    super.didUpdateWidget(old);
    if (old.controller == controller) return;
    old.controller.removeListener(_changed);
    controller.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    controller.removeListener(_changed);
    super.dispose();
  }

  /// Once the session is over, nothing from the vault may stay in front of the
  /// page that says so: an open PDF or photo, one still loading, a half-typed
  /// item.
  void _changed() {
    final wasOpen = _open;
    _open = controller.state is ViewerOpen;
    if (wasOpen && !_open) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Scaffold(
        body: switch (controller.state) {
          ViewerStarting() => const OpenPage(code: null),
          ViewerOpening() => const OpenPage(code: null, opening: true),
          ViewerShowingCode(:final code) => OpenPage(code: code.encode(), label: code.label),
          ViewerUnavailable(:final message) => EndedPage(
            title: message,
            body: 'You can still use Vaulty on your phone. Everything you keep is there.',
          ),
          ViewerOpen() && final open => VaultView(state: open, controller: controller),
          ViewerEnded(:final reason) => EndedPage(
            title: switch (reason) {
              EndReason.expired => 'Your session ended',
              EndReason.removed => 'Your phone signed this computer out',
              EndReason.signedOut => 'You’re signed out',
              EndReason.failed => 'That didn’t work',
            },
            body: switch (reason) {
              EndReason.failed => 'Couldn’t open your vault here. Check your connection and scan a new code.',
              _ =>
                'Nothing from your vault is kept on this computer. Everything you saved is in your vault, on your phone.',
            },
            onNewCode: controller.start,
          ),
        },
      ),
    );
  }
}

/// A page outside the vault: the wordmark on top, links at the bottom, and
/// [child] in between, kept to the design's 1240px column.
class _Frame extends StatelessWidget {
  const _Frame({required this.child, this.headerEnd, this.footerStart});

  final Widget child;
  final Widget? headerEnd;
  final Widget? footerStart;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final side = narrow ? 20.0 : 32.0;
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: Padding(
              // The design's 1240px column, centred.
              padding: EdgeInsets.fromLTRB(
                math.max(side, (box.maxWidth - 1240) / 2 + side),
                narrow ? 20 : 28,
                math.max(side, (box.maxWidth - 1240) / 2 + side),
                20,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Wordmark(size: 30, onTap: () => SiteLinks.open('/')),
                      const SizedBox(width: 16),
                      Expanded(
                        child: headerEnd == null
                            ? const SizedBox()
                            : Align(
                                alignment: Alignment.centerRight,
                                child: FittedBox(fit: BoxFit.scaleDown, child: headerEnd),
                              ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: narrow ? 28 : 32),
                    child: Center(child: child),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: context.web.line)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 32,
                        runSpacing: 8,
                        children: [?footerStart, const SiteLinks()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "Open your vault with your phone": the steps and the QR code. With no
/// [code] yet it shows a spinner in the card, and "Approved" once [opening].
class OpenPage extends StatefulWidget {
  const OpenPage({super.key, required this.code, this.label, this.opening = false});

  final String? code;

  /// What the phone will call this browser.
  final String? label;
  final bool opening;

  @override
  State<OpenPage> createState() => _OpenPageState();
}

class _OpenPageState extends State<OpenPage> {
  DateTime _shownAt = DateTime.now();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _startTick();
  }

  @override
  void didUpdateWidget(OpenPage old) {
    super.didUpdateWidget(old);
    if (old.code != widget.code) {
      _shownAt = DateTime.now();
      _startTick();
    }
  }

  void _startTick() {
    _tick?.cancel();
    if (widget.code == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String get _left {
    final left = ViewerController.codeRefresh - DateTime.now().difference(_shownAt);
    final s = left.isNegative ? 0 : left.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final steps = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        accentTitle(
          context,
          'Open your vault with your phone',
          webHeading(context, wide ? 60 : 40).copyWith(height: 1.03, letterSpacing: wide ? -2.4 : -1.6),
        ),
        const SizedBox(height: 18),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Text(
            'No password to type here. Scan the code, approve it, and use your vault on this computer for up to an '
            'hour.',
            style: webText(context, 18, height: 1.5, color: c.inkSoft),
          ),
        ),
        const SizedBox(height: 36),
        const _Step(
          n: 1,
          title: 'Open Vaulty on your phone',
          body: 'Go to You, then Account, then Open on a computer.',
        ),
        const SizedBox(height: 20),
        const _Step(n: 2, title: 'Scan this code', body: 'Only scan a code on a site you opened yourself.'),
        const SizedBox(height: 20),
        _Step(
          n: 3,
          title: 'Check the name, then approve',
          body: 'Your phone should say “${widget.label ?? 'A browser'}”.',
        ),
      ],
    );
    final card = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 432),
      child: Container(
        padding: const EdgeInsets.all(28),
        decoration: webHero(context, radius: 36),
        child: _codeCard(context),
      ),
    );
    return _Frame(
      headerEnd: TextButton(
        onPressed: () => SiteLinks.open('/'),
        style: TextButton.styleFrom(
          foregroundColor: c.brand,
          minimumSize: const Size(44, 44),
          textStyle: webText(context, 15, weight: FontWeight.w600),
        ),
        child: const Text('New to Vaulty?'),
      ),
      footerStart: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          VIcon(G.lock, size: 20, color: c.inkSoft),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              'Decrypted in this tab only. Closing it forgets everything.',
              style: webText(context, 14, color: c.inkSoft),
            ),
          ),
        ],
      ),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: steps),
                const SizedBox(width: 88),
                card,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                steps,
                const SizedBox(height: 40),
                Center(child: card),
              ],
            ),
    );
  }

  Widget _codeCard(BuildContext context) {
    if (widget.opening) {
      return AspectRatio(
        aspectRatio: 1,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: const BoxDecoration(color: kAcid, shape: BoxShape.circle),
                child: const Center(child: VIcon(G.check, size: 42, color: kAcidInk, stroke: 2.2)),
              ),
              const SizedBox(height: 22),
              Text(
                'Approved',
                style: webText(context, 24, weight: FontWeight.w700, tracking: -.02, color: kOnHero),
              ),
              const SizedBox(height: 4),
              Text(
                'Opening your vault in this browser…',
                style: webText(context, 15, color: kOnHeroSoft),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    final code = widget.code;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          // A QR code reads best dark on light, in either theme.
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
          child: AspectRatio(
            aspectRatio: 1,
            child: code == null
                ? const Center(child: Spinner(size: 28, color: Color(0xFF151419)))
                : Semantics(
                    label: 'QR code to scan with Vaulty on your phone',
                    child: QrImageView(
                      data: code,
                      padding: EdgeInsets.zero,
                      backgroundColor: Colors.white,
                      eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF151419)),
                      dataModuleStyle: const QrDataModuleStyle(
                        dataModuleShape: QrDataModuleShape.square,
                        color: Color(0xFF151419),
                      ),
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            const VIcon(G.phone, size: 26, color: kOnHero),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    code == null ? 'Getting a code' : 'New code in $_left',
                    style: webText(context, 16, weight: FontWeight.w600, color: kOnHero),
                  ),
                  Text('Waiting for your phone', style: webText(context, 14.5, color: kOnHeroSoft)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.n, required this.title, required this.body});

  final int n;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: webLens(context),
          child: Text('$n', style: webNumber(context, 18, color: c.brand).copyWith(letterSpacing: 0)),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: webText(context, 17, weight: FontWeight.w600, tracking: -.01)),
                Text(body, style: webText(context, 15, height: 1.5, color: c.inkSoft)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// After a session, or when the site can't open a vault: Vo, a title, and
/// a way to start again.
class EndedPage extends StatelessWidget {
  const EndedPage({super.key, required this.title, required this.body, this.onNewCode});

  final String title;
  final String body;
  final VoidCallback? onNewCode;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return _Frame(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Mascot(size: 148, mood: MascotMood.wink, animate: false),
            const SizedBox(height: 22),
            accentTitle(
              context,
              title,
              webHeading(context, wide ? 60 : 40).copyWith(letterSpacing: wide ? -2.4 : -1.6),
              align: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Text(
              body,
              textAlign: TextAlign.center,
              style: webText(context, 18, height: 1.5, color: context.vc.inkSoft),
            ),
            const SizedBox(height: 32),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 12,
              children: [
                if (onNewCode != null)
                  WebButton(label: 'Show a new code', icon: G.scan, height: 56, fontSize: 16, onPressed: onNewCode),
                WebButton(
                  label: 'Go to the home page',
                  kind: WebButtonKind.glass,
                  height: 56,
                  fontSize: 16,
                  onPressed: () => SiteLinks.open('/'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Links back to the website's own pages (tool/build_site.dart), in this tab.
class SiteLinks extends StatelessWidget {
  const SiteLinks({super.key});

  static const links = {
    'About': '/about/',
    'Privacy': '/privacy/',
    'Terms': '/terms/',
    'Delete your data': '/delete-account/',
  };

  /// Opens a page of the site in this tab. Swapped out in tests.
  @visibleForTesting
  static void Function(String path) open = (path) => launchUrl(Uri.parse(path), webOnlyWindowName: '_self');

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Semantics(
      container: true,
      label: 'Site',
      child: Wrap(
        spacing: 8,
        runSpacing: 0,
        children: [
          // TextButtons, so each link takes keyboard focus and opens with Enter.
          for (final MapEntry(key: label, value: path) in links.entries)
            Semantics(
              link: true,
              child: TextButton(
                onPressed: () => open(path),
                style: TextButton.styleFrom(
                  foregroundColor: c.inkSoft,
                  textStyle: webText(context, 14, weight: FontWeight.w600),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(44, 44),
                ),
                child: Text(label),
              ),
            ),
        ],
      ),
    );
  }
}
