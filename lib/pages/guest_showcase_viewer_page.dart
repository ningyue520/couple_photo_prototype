import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/guest_showcase_lock_controller.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../theme/app_motion.dart';
import '../theme/gallery_theme_pack.dart';
import '../widgets/glass_toast.dart';
import 'guest_showcase_photos.dart';

/// Installed before either navigator, so even a dialog pushed by the hidden
/// application cannot rise above the guest surface or receive a back event.
class GuestShowcaseBoundary extends StatefulWidget {
  const GuestShowcaseBoundary({super.key, required this.child});

  final Widget child;

  @override
  State<GuestShowcaseBoundary> createState() => _GuestShowcaseBoundaryState();
}

class _GuestShowcaseBoundaryState extends State<GuestShowcaseBoundary>
    with WidgetsBindingObserver {
  final controller = GuestShowcaseLockController.instance;
  final _guest = GlobalKey<_GuestShowcaseViewerPageState>();
  late bool _cold = controller.locked;
  bool _returning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller.addListener(_changed);
  }

  @override
  void dispose() {
    controller.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _changed() {
    _returning = !controller.locked && !AppMotion.reduceMotionOf(context);
    if (!controller.locked) _cold = false;
    setState(() {});
  }

  @override
  Future<bool> didPopRoute() async {
    if (!controller.locked) return false;
    _guest.currentState?.onBack();
    return true;
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) =>
      controller.locked;

  @override
  void handleCommitBackGesture() => _guest.currentState?.onBack();

  @override
  Widget build(BuildContext context) {
    final locked = controller.locked;
    return Stack(
      textDirection: TextDirection.ltr,
      fit: StackFit.expand,
      children: [
        if (!_cold)
          Offstage(
            offstage: locked,
            child: ExcludeFocus(
              excluding: locked,
              child: TickerMode(enabled: !locked, child: widget.child),
            ),
          ),
        if (_returning)
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 1, end: 0),
            duration: const Duration(milliseconds: 200),
            onEnd: () => setState(() => _returning = false),
            builder: (_, opacity, _) =>
                ColoredBox(color: Colors.black.withValues(alpha: opacity)),
          ),
        if (locked)
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.eveningCinema),
            ),
            home: GuestShowcaseViewerPage(key: _guest),
          ),
      ],
    );
  }
}

class GuestShowcaseViewerPage extends StatefulWidget {
  const GuestShowcaseViewerPage({super.key});

  @override
  State<GuestShowcaseViewerPage> createState() =>
      _GuestShowcaseViewerPageState();
}

class _GuestShowcaseViewerPageState extends State<GuestShowcaseViewerPage>
    with WidgetsBindingObserver {
  final lock = GuestShowcaseLockController.instance;
  bool _resumed = true;
  bool _verify = false;
  bool _pending = false;
  String _digits = '';
  String _message = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resumed =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _resumed = state == AppLifecycleState.resumed;
      _digits = '';
    });
  }

  void onBack() {
    if (!_resumed || _pending) return;
    if (_verify && lock.photos.isNotEmpty) {
      _cancel();
      return;
    }
    unawaited(HapticFeedback.lightImpact());
    GlassToast.show(
      context,
      '展示已锁定，请由机主验证后退出',
      theme: AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      ),
    );
  }

  void _cancel() {
    setState(() {
      _verify = false;
      _digits = '';
      _message = '';
    });
  }

  Future<void> _authenticate({bool usePin = false}) async {
    if (_pending || !_resumed) return;
    final pin = usePin ? _digits : null;
    setState(() {
      _pending = true;
      _verify = true;
      _message = '';
      _digits = '';
    });
    final ok = await lock.verify(pin: pin);
    if (!mounted || ok) return;
    setState(() {
      _pending = false;
      _message = '验证未通过，请稍后重试';
    });
  }

  Widget _owner() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline_rounded, size: 34),
            const SizedBox(height: 12),
            Text(
              '验证机主身份',
              style: ThemeTypography.titleStyle(
                color: Colors.white,
                fontSize: 22,
              ),
            ),
            if (_message.isNotEmpty) Text(_message),
            if (_pending)
              const Padding(
                padding: EdgeInsets.all(20),
                child: CircularProgressIndicator(),
              )
            else ...[
              if (lock.biometric)
                TextButton.icon(
                  key: const Key('guest_biometric'),
                  onPressed: _authenticate,
                  icon: const Icon(Icons.fingerprint),
                  label: const Text('使用生物识别退出'),
                ),
              if (lock.primary) ...[
                const SizedBox(height: 8),
                const Text('输入暗室主密码'),
                Text(
                  '● ' * _digits.length,
                  style: const TextStyle(fontSize: 18),
                ),
                for (final row in ['123', '456', '789', '<0>'])
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final key in row.split(''))
                        SizedBox(
                          width: 78,
                          height: 52,
                          child: TextButton(
                            key: ValueKey('guest_key_$key'),
                            onPressed: switch (key) {
                              '<' =>
                                _digits.isEmpty
                                    ? null
                                    : () => setState(() {
                                        _digits = _digits.substring(
                                          0,
                                          _digits.length - 1,
                                        );
                                      }),
                              '>' =>
                                _digits.length < 4
                                    ? null
                                    : () => _authenticate(usePin: true),
                              _ =>
                                _digits.length >= 8
                                    ? null
                                    : () => setState(() => _digits += key),
                            },
                            child: switch (key) {
                              '<' => const Icon(
                                Icons.backspace_outlined,
                                semanticLabel: '退格',
                              ),
                              '>' => const Icon(
                                Icons.check,
                                semanticLabel: '验证退出',
                              ),
                              _ => Text(
                                key,
                                style: ThemeTypography.numeralStyle(
                                  color: Colors.white,
                                  fontSize: 21,
                                ),
                              ),
                            },
                          ),
                        ),
                    ],
                  ),
              ],
              if (!lock.primary && !lock.biometric) ...[
                const Text('暂时无法验证机主身份'),
                TextButton(onPressed: lock.restore, child: const Text('重新检查')),
              ],
              if (lock.photos.isNotEmpty)
                TextButton(onPressed: _cancel, child: const Text('继续看图')),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) onBack();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: !_resumed
            ? const SizedBox.expand()
            : _verify || lock.photos.isEmpty
            ? SafeArea(child: _owner())
            : Stack(
                fit: StackFit.expand,
                children: [
                  GuestShowcasePhotos(
                    photos: lock.photos,
                    initialId: lock.initialId,
                  ),
                  Align(
                    alignment: Alignment.topRight,
                    child: SafeArea(
                      minimum: const EdgeInsets.all(12),
                      child: IconButton.filledTonal(
                        key: const Key('guest_exit_lock'),
                        tooltip: '验证机主身份并退出展示',
                        icon: const Icon(Icons.lock_outline_rounded),
                        onPressed: () {
                          if (lock.biometric) {
                            unawaited(_authenticate());
                          } else {
                            setState(() => _verify = true);
                          }
                        },
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
