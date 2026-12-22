import 'package:camera/camera.dart';

/// Web version: preview only.
class Detector {
  bool get supported => false;
  ImageFormatGroup get imageFormat => ImageFormatGroup.unknown;
  Future<void> load() async {}
  Future<void> start(CameraController c, void Function(bool) onResult) async {}
  void close() {}
}
