import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'detector_stub.dart' if (dart.library.io) 'detector_io.dart';

void main() => runApp(const MaterialApp(home: DetectorPage()));

class DetectorPage extends StatefulWidget {
  const DetectorPage({super.key});

  @override
  State<DetectorPage> createState() => _DetectorPageState();
}

class _DetectorPageState extends State<DetectorPage> {
  final _detector = Detector();
  CameraController? _camera;
  String _status = 'Starting...';
  Color _color = Colors.grey;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final cameras = await availableCameras();
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final camera = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: _detector.imageFormat,
      );
      await camera.initialize();
      if (!mounted) {
        await camera.dispose();
        return;
      }
      setState(() => _camera = camera);

      await _detector.load();
      if (!mounted) return;
      if (!_detector.supported) {
        setState(() => _status = 'Detection not supported on web');
        return;
      }
      await _detector.start(camera, (alert) {
        if (!mounted) return;
        setState(() {
          _status = alert ? 'Alert!' : 'Clear';
          _color = alert ? Colors.red : Colors.green;
        });
      });
    } catch (e) {
      debugPrint('DeerDetector: $e');
      if (mounted) setState(() => _status = 'Camera or model failed');
    }
  }

  @override
  void dispose() {
    _camera?.dispose();
    _detector.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: _camera == null
                    ? const CircularProgressIndicator()
                    : CameraPreview(_camera!),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(24),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircleAvatar(radius: 16, backgroundColor: _color),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(_status, style: const TextStyle(fontSize: 24)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
