import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

/// Android and iOS version.
class Detector {
  static const _size = 224;
  static const _historySize = 4;

  Interpreter? _interpreter;
  List<String> _labels = [];
  final List<int> _history = [];
  bool _busy = false;

  bool get supported => true;
  ImageFormatGroup get imageFormat =>
      Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420;

  Future<void> load() async {
    final text = await rootBundle.loadString('assets/labels.txt');
    _labels = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    _interpreter?.close();
    _interpreter = await Interpreter.fromAsset('assets/model.tflite');
  }

  Future<void> start(CameraController camera, void Function(bool) onResult) {
    // iOS frames normally arrive upright already.
    final rotation = Platform.isIOS ? 0 : camera.description.sensorOrientation;
    return camera.startImageStream((image) async {
      if (_busy || _interpreter == null) return; // drop frames while busy
      _busy = true;
      try {
        final output = [List<int>.filled(_labels.length, 0)];
        _interpreter!.run(_toInput(image, rotation), output);

        var best = 0;
        for (var i = 1; i < output[0].length; i++) {
          if (output[0][i] > output[0][best]) best = i;
        }
        final percent = (output[0][best] / 255 * 100).toInt();

        _history.add(percent);
        if (_history.length > _historySize) _history.removeAt(0);
        final smoothed = _history.reduce((a, b) => a + b) ~/ _history.length;

        debugPrint(
          'Label: ${_labels[best]}, Raw%: $percent, Smoothed%: $smoothed',
        );
        onResult(smoothed > 75);
      } catch (e) {
        debugPrint('Inference failed: $e');
      } finally {
        _busy = false;
      }
    });
  }

  /// Center-crop, rotate upright and resize to 224x224 RGB bytes.
  Uint8List _toInput(CameraImage image, int rotation) {
    final input = Uint8List(_size * _size * 3);
    final side = image.width < image.height ? image.width : image.height;
    final left = (image.width - side) ~/ 2;
    final top = (image.height - side) ~/ 2;
    var n = 0;

    for (var row = 0; row < _size; row++) {
      for (var col = 0; col < _size; col++) {
        final u = col * side ~/ _size;
        final v = row * side ~/ _size;
        var x = u, y = v;
        if (rotation == 90) {
          x = v;
          y = side - 1 - u;
        } else if (rotation == 180) {
          x = side - 1 - u;
          y = side - 1 - v;
        } else if (rotation == 270) {
          x = side - 1 - v;
          y = u;
        }
        x += left;
        y += top;

        final p0 = image.planes[0];
        if (Platform.isIOS) {
          final i = y * p0.bytesPerRow + x * 4; // BGRA
          input[n++] = p0.bytes[i + 2];
          input[n++] = p0.bytes[i + 1];
          input[n++] = p0.bytes[i];
        } else {
          final pu = image.planes[1];
          final pv = image.planes[2];
          final uv = (y ~/ 2) * pu.bytesPerRow + (x ~/ 2) * pu.bytesPerPixel!;
          final luma = p0.bytes[y * p0.bytesPerRow + x];
          final cb = pu.bytes[uv] - 128;
          final cr = pv.bytes[uv] - 128;
          input[n++] = (luma + 1.402 * cr).round().clamp(0, 255);
          input[n++] = (luma - 0.344 * cb - 0.714 * cr).round().clamp(0, 255);
          input[n++] = (luma + 1.772 * cb).round().clamp(0, 255);
        }
      }
    }
    return input;
  }

  void close() {
    _interpreter?.close();
    _interpreter = null;
    _history.clear();
  }
}
