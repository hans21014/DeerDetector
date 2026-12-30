import 'package:camera/camera.dart';

import 'detection.dart';

/// Web version: preview only.
class Detector {
  bool get supported => false;
  ModelKind? get kind => null;
  ImageFormatGroup get imageFormat => ImageFormatGroup.unknown;
  Future<void> load() async {}
  Future<void> start(
    CameraController c,
    void Function(DetectorResult) onResult,
  ) async {}
  void close() {}
}
