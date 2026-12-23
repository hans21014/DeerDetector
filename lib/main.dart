import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'detector_stub.dart' if (dart.library.io) 'detector_io.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Detection assumes an upright portrait camera, so keep the UI in portrait.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const DeerDetectorApp());
}

class DeerDetectorApp extends StatelessWidget {
  const DeerDetectorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DeerDetector',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark, // camera apps read best in dark
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      home: const DetectorPage(),
    );
  }
}

ThemeData _buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF2E7D4F), // pine green
    brightness: brightness,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.black,
    textTheme: Typography.material2021().white.apply(
          bodyColor: Colors.white,
          displayColor: Colors.white,
        ),
  );
}

enum DetectorState {
  starting,
  clear,
  alert,
  unsupported,
  permissionDenied,
  failed,
}

extension on DetectorState {
  String get label => switch (this) {
        DetectorState.starting => 'Starting…',
        DetectorState.clear => 'Clear',
        DetectorState.alert => 'Alert!',
        DetectorState.unsupported => 'Detection not supported on web',
        DetectorState.permissionDenied =>
          'Camera access is off. Allow it in Settings.',
        DetectorState.failed => 'Camera or model failed',
      };

  IconData get icon => switch (this) {
        DetectorState.starting => Icons.hourglass_top_rounded,
        DetectorState.clear => Icons.check_circle_rounded,
        DetectorState.alert => Icons.warning_amber_rounded,
        DetectorState.unsupported => Icons.web_asset_off_rounded,
        DetectorState.permissionDenied => Icons.no_photography_rounded,
        DetectorState.failed => Icons.videocam_off_rounded,
      };

  Color get color => switch (this) {
        DetectorState.starting => const Color(0xFF9E9E9E),
        DetectorState.clear => const Color(0xFF4CD27A),
        DetectorState.alert => const Color(0xFFFF4D4D),
        DetectorState.unsupported => const Color(0xFFFFB74D),
        DetectorState.permissionDenied => const Color(0xFFFFB74D),
        DetectorState.failed => const Color(0xFFFFB74D),
      };
}

class DetectorPage extends StatefulWidget {
  const DetectorPage({super.key});

  @override
  State<DetectorPage> createState() => _DetectorPageState();
}

class _DetectorPageState extends State<DetectorPage>
    with WidgetsBindingObserver {
  final _detector = Detector();
  CameraController? _camera;
  DetectorState _state = DetectorState.starting;

  /// Bumped on every start and stop so that stale async work can bail out.
  int _session = 0;

  /// True while the app is in the background and the camera is released.
  bool _suspended = false;

  // The player is created on the first beep, not at startup.
  AudioPlayer? _player;
  final _beep = _buildBeepWav();
  Timer? _beepTimer;
  bool _muted = false;

  /// Starts or stops the repeating alert beep to match the current state.
  void _syncBeep() {
    final shouldBeep = _state == DetectorState.alert && !_muted;
    if (shouldBeep && _beepTimer == null) {
      _playBeep();
      _beepTimer = Timer.periodic(
        const Duration(milliseconds: 700),
        (_) => _playBeep(),
      );
    } else if (!shouldBeep) {
      _beepTimer?.cancel();
      _beepTimer = null;
      _player?.stop();
    }
  }

  AudioPlayer _createPlayer() {
    final player = AudioPlayer();
    // Let the alert play even when the iOS silent switch is on.
    player
        .setAudioContext(
          AudioContext(
            iOS: AudioContextIOS(
              category: AVAudioSessionCategory.playback,
              options: const {AVAudioSessionOptions.mixWithOthers},
            ),
          ),
        )
        .catchError((Object e) => debugPrint('DeerDetector audio context: $e'));
    return player;
  }

  void _playBeep() {
    try {
      _player ??= _createPlayer();
      _player!.play(BytesSource(_beep)).catchError((Object e) {
        debugPrint('DeerDetector beep: $e');
      });
    } catch (e) {
      debugPrint('DeerDetector beep: $e');
    }
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    _syncBeep();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  bool _isPermissionError(String code) =>
      code == 'CameraAccessDenied' ||
      code == 'CameraAccessDeniedWithoutPrompt' ||
      code == 'CameraAccessRestricted';

  Future<void> _start() async {
    final session = ++_session;
    bool stale() => !mounted || session != _session;
    CameraController? camera;

    try {
      final cameras = await availableCameras();
      if (stale()) return;
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      camera = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: _detector.imageFormat,
      );
      await camera.initialize();
      if (stale()) {
        await camera.dispose();
        return;
      }
      setState(() => _camera = camera);

      await _detector.load();
      if (stale()) return;
      if (!_detector.supported) {
        setState(() => _state = DetectorState.unsupported);
        return;
      }
      await _detector.start(camera, (alert) {
        if (stale()) return;
        setState(() {
          _state = alert ? DetectorState.alert : DetectorState.clear;
        });
        _syncBeep();
      });
    } on CameraException catch (e) {
      debugPrint('DeerDetector camera: ${e.code} ${e.description}');
      await _discard(camera);
      if (!stale()) {
        setState(() {
          _camera = null;
          _state = _isPermissionError(e.code)
              ? DetectorState.permissionDenied
              : DetectorState.failed;
        });
      }
    } catch (e) {
      debugPrint('DeerDetector: $e');
      await _discard(camera);
      if (!stale()) {
        setState(() {
          _camera = null;
          _state = DetectorState.failed;
        });
      }
    }
  }

  Future<void> _discard(CameraController? camera) async {
    if (camera == null) return;
    try {
      await camera.dispose();
    } catch (e) {
      debugPrint('DeerDetector dispose: $e');
    }
  }

  /// Releases the camera and model and silences the beep.
  Future<void> _stop() async {
    _session++;
    final camera = _camera;
    if (mounted) {
      setState(() {
        _camera = null;
        _state = DetectorState.starting;
      });
    }
    _syncBeep();
    await _discard(camera);
    _detector.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only "paused" means the app left the screen. "inactive" also fires for
    // permission dialogs, and restarting the camera then would break startup.
    if (state == AppLifecycleState.paused && !_suspended) {
      _suspended = true;
      _stop();
    } else if (state == AppLifecycleState.resumed && _suspended) {
      _suspended = false;
      _start();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session++;
    _beepTimer?.cancel();
    _player?.dispose();
    _camera?.dispose();
    _detector.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      ),
      child: Scaffold(
        extendBody: true,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _CameraBackdrop(camera: _camera, state: _state),
            // Soft scrim so glass and text stay legible over bright scenes.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x66000000),
                    Color(0x00000000),
                    Color(0x99000000),
                  ],
                  stops: [0, 0.4, 1],
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                child: Column(
                  children: [
                    Row(
                      children: [
                        const _TitleChip(),
                        const Spacer(),
                        _GlassIconButton(
                          icon: _muted
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          tooltip: _muted ? 'Unmute alerts' : 'Mute alerts',
                          onPressed: _toggleMute,
                        ),
                      ],
                    ),
                    const Spacer(),
                    _StatusPanel(state: _state),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Full-bleed camera preview, cropped to fill the screen.
class _CameraBackdrop extends StatelessWidget {
  const _CameraBackdrop({required this.camera, required this.state});

  final CameraController? camera;
  final DetectorState state;

  @override
  Widget build(BuildContext context) {
    final cam = camera;
    if (cam == null || !cam.value.isInitialized) {
      // Spinner only while starting; errors get a static placeholder.
      if (state == DetectorState.starting) {
        return const Center(child: CircularProgressIndicator());
      }
      return ColoredBox(
        color: const Color(0xFF0B1A12),
        child: Center(
          child: Icon(
            state.icon,
            size: 72,
            color: state.color.withValues(alpha: 0.5),
          ),
        ),
      );
    }
    final size = cam.value.previewSize;
    if (size == null) return CameraPreview(cam);
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          // previewSize is reported in landscape; swap for portrait display.
          width: size.height,
          height: size.width,
          child: CameraPreview(cam),
        ),
      ),
    );
  }
}

class _TitleChip extends StatelessWidget {
  const _TitleChip();

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: 20,
      blur: 16,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.pets_rounded,
              size: 18, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            'DeerDetector',
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: 24,
      blur: 16,
      padding: EdgeInsets.zero,
      child: IconButton(
        onPressed: onPressed,
        tooltip: tooltip,
        icon: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: Icon(icon, key: ValueKey(icon)),
        ),
        iconSize: 24,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      ),
    );
  }
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({required this.state});

  final DetectorState state;

  @override
  Widget build(BuildContext context) {
    final color = state.color;
    return Semantics(
      liveRegion: true,
      label: state.label,
      excludeSemantics: true,
      child: GlassSurface(
        radius: 32,
        blur: 24,
        tint: color,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: 0.25),
                border: Border.all(
                  color: color.withValues(alpha: 0.8),
                  width: 1.5,
                ),
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: Icon(state.icon, key: ValueKey(state), color: color),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: Text(
                  state.label,
                  key: ValueKey(state),
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Frosted-glass surface: blurred backdrop, tinted gradient, bright edge
/// highlight, soft shadow. Use sparingly; each one adds a BackdropFilter layer.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.blur = 20,
    this.tint,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final double radius;
  final double blur;
  final Color? tint;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final tintColor = tint ?? Colors.white;
    final borderRadius = BorderRadius.circular(radius);

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 30,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              padding: padding,
              decoration: BoxDecoration(
                borderRadius: borderRadius,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Colors.white.withValues(alpha: 0.18),
                    tintColor.withValues(alpha: 0.10),
                  ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.28),
                  width: 1,
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Builds a short sine-wave beep as an in-memory WAV, so no audio asset is needed.
Uint8List _buildBeepWav({
  int hz = 1000,
  int ms = 180,
  int sampleRate = 22050,
}) {
  final n = sampleRate * ms ~/ 1000;
  final data = ByteData(44 + n * 2);

  void tag(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      data.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  data.setUint32(4, 36 + n * 2, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  data.setUint32(16, 16, Endian.little); // PCM chunk size
  data.setUint16(20, 1, Endian.little); // PCM format
  data.setUint16(22, 1, Endian.little); // mono
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little); // block align
  data.setUint16(34, 16, Endian.little); // bits per sample
  tag(36, 'data');
  data.setUint32(40, n * 2, Endian.little);

  final fade = (sampleRate * 0.01).round(); // 10 ms fade avoids clicks
  for (var i = 0; i < n; i++) {
    final env = math.min(1.0, math.min(i, n - 1 - i) / fade);
    final sample = math.sin(2 * math.pi * hz * i / sampleRate) * 0.7 * env;
    data.setInt16(44 + i * 2, (sample * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}
