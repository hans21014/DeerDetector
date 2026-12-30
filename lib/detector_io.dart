import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import 'detection.dart';
import 'frame_geometry.dart';
import 'yolo_decode.dart';

/// Android and iOS version.
///
/// Picks the engine from the model files bundled in `assets/`:
///  * `yolo.tflite` (checked first), or any model whose output looks like a
///    YOLO detector: runs as YOLO and returns boxes with confidences.
///    Optional `yolo_labels.txt` has one class name per line.
///  * `model.tflite` with a flat [1, classes] output: runs as a Teachable
///    Machine classifier (labels in `labels.txt`).
///  * A `.pt` file cannot run on a phone. If that is all there is, the person
///    is told to export it to TFLite.
class Detector {
  static const _tmSize = 224;
  static const _historySize = 4;
  static const _tmAlertPercent = 75;
  static const _yoloShowConfidence = 0.25;
  static const _yoloAlertConfidence = 0.5;
  static const _modelCandidates = ['assets/yolo.tflite', 'assets/model.tflite'];

  Interpreter? _interpreter;
  ModelKind? _kind;
  List<String> _labels = [];
  bool _busy = false;

  // Classifier state.
  final List<int> _history = [];
  int _classCount = 0;
  int _deerIndex = -1;

  // YOLO state.
  YoloLayout _layout = YoloLayout.channelsFirst;
  int _yoloSize = 640;
  List<List<List<double>>>? _yoloOut;
  final List<bool> _hits = [];
  Set<int> _alertClasses = {};

  bool get supported => true;
  ModelKind? get kind => _kind;
  ImageFormatGroup get imageFormat =>
      Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420;

  static String _stripIndex(String label) =>
      label.trim().replaceFirst(RegExp(r'^\d+\s+'), '');

  /// "Deer" counts, "Not Deer" does not.
  static bool _isDeerLabel(String label) {
    final n = _stripIndex(label).toLowerCase();
    return n.contains('deer') && !n.startsWith('not') && !n.startsWith('no ');
  }

  static Future<List<String>> _readLines(String asset) async {
    final text = await rootBundle.loadString(asset);
    return text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
  }

  Future<void> load() async {
    close();

    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final assets = manifest.listAssets();
    final ptFiles = assets
        .where((a) => a.toLowerCase().endsWith('.pt'))
        .toList();
    final path = _modelCandidates.where(assets.contains).firstOrNull;

    if (path == null) {
      if (ptFiles.isNotEmpty) {
        final name = ptFiles.first.split('/').last;
        throw ModelProblem(
          '$name is a PyTorch file and cannot run on a phone. Export it with '
          '"yolo export model=$name format=tflite" and add the result as '
          'assets/yolo.tflite.',
        );
      }
      throw const ModelProblem(
        'No model found. Add assets/yolo.tflite or assets/model.tflite.',
      );
    }
    if (ptFiles.isNotEmpty) {
      debugPrint(
        'Ignoring ${ptFiles.join(', ')}: .pt files cannot run on a phone. '
        'Using $path.',
      );
    }

    final interpreter = await Interpreter.fromAsset(path);
    try {
      final inTensor = interpreter.getInputTensor(0);
      final inShape = inTensor.shape;
      final outShape = interpreter.getOutputTensor(0).shape;
      final inType = inTensor.type.toString().toLowerCase();
      final outType = interpreter
          .getOutputTensor(0)
          .type
          .toString()
          .toLowerCase();
      debugPrint(
        'Model $path: input $inShape $inType, output $outShape $outType',
      );

      if (outShape.length == 2) {
        await _setUpClassifier(inShape, inType, outShape);
      } else if (yoloLayoutForShape(outShape) case final layout?) {
        await _setUpYolo(inShape, inType, outType, outShape, layout, assets);
      } else {
        throw ModelProblem('Unrecognized model output shape $outShape.');
      }
      _interpreter = interpreter;
    } catch (_) {
      interpreter.close();
      rethrow;
    }
  }

  Future<void> _setUpClassifier(
    List<int> inShape,
    String inType,
    List<int> outShape,
  ) async {
    if (inShape.length != 4 || inShape[1] != _tmSize || inShape[2] != _tmSize) {
      throw ModelProblem('Unexpected classifier input shape $inShape.');
    }
    if (!inType.contains('uint8')) {
      throw const ModelProblem(
        'Export the Teachable Machine model as quantized TensorFlow Lite.',
      );
    }
    _labels = await _readLines('assets/labels.txt');
    _classCount = outShape[1];
    _deerIndex = _labels.indexWhere(_isDeerLabel);
    _kind = ModelKind.classifier;
  }

  Future<void> _setUpYolo(
    List<int> inShape,
    String inType,
    String outType,
    List<int> outShape,
    YoloLayout layout,
    Iterable<String> assets,
  ) async {
    if (!inType.contains('float32') || !outType.contains('float32')) {
      throw const ModelProblem(
        'Export the YOLO model as float32 TFLite (no int8): '
        'yolo export model=best.pt format=tflite',
      );
    }
    if (inShape.length != 4 || inShape[3] != 3 || inShape[1] != inShape[2]) {
      throw ModelProblem('Unexpected YOLO input shape $inShape.');
    }
    _yoloSize = inShape[1];
    _layout = layout;

    final classes = switch (layout) {
      YoloLayout.channelsFirst => outShape[1] - 4,
      YoloLayout.channelsLast => outShape[2] - 4,
      YoloLayout.endToEnd => 0,
    };
    if (assets.contains('assets/yolo_labels.txt')) {
      _labels = (await _readLines('assets/yolo_labels.txt'))
          .map(_stripIndex)
          .toList();
    } else if (classes == 1) {
      _labels = ['Deer'];
    } else {
      _labels = List.generate(classes, (i) => 'Class $i');
    }

    // Alert on deer classes; if none is named deer, alert on anything.
    _alertClasses = {
      for (var i = 0; i < _labels.length; i++)
        if (_isDeerLabel(_labels[i])) i,
    };

    _yoloOut = [
      List.generate(outShape[1], (_) => List<double>.filled(outShape[2], 0.0)),
    ];
    _kind = ModelKind.yolo;
  }

  Future<void> start(
    CameraController camera,
    void Function(DetectorResult) onResult,
  ) {
    // iOS frames normally arrive upright already.
    final rotation = Platform.isIOS ? 0 : camera.description.sensorOrientation;
    return camera.startImageStream((image) async {
      if (_busy || _interpreter == null) return; // drop frames while busy
      _busy = true;
      try {
        final result = _kind == ModelKind.yolo
            ? _runYolo(image, rotation)
            : _runClassifier(image, rotation);
        onResult(result);
      } catch (e) {
        debugPrint('Inference failed: $e');
      } finally {
        _busy = false;
      }
    });
  }

  // ---- Teachable Machine classifier (unchanged behavior) ------------------

  DetectorResult _runClassifier(CameraImage image, int rotation) {
    final output = [List<int>.filled(_classCount, 0)];
    _interpreter!.run(_toClassifierInput(image, rotation), output);

    var best = 0;
    for (var i = 1; i < output[0].length; i++) {
      if (output[0][i] > output[0][best]) best = i;
    }
    final topPercent = output[0][best] / 255 * 100;
    // Smooth the deer score itself, so a confident "Not Deer" never alerts.
    final watched = _deerIndex >= 0
        ? output[0][_deerIndex] / 255 * 100
        : topPercent;

    _history.add(watched.round());
    if (_history.length > _historySize) _history.removeAt(0);
    final smoothed = _history.reduce((a, b) => a + b) ~/ _history.length;

    final name = best < _labels.length
        ? _stripIndex(_labels[best])
        : 'Class $best';
    debugPrint(
      'Label: $name, Top%: ${topPercent.round()}, Smoothed%: $smoothed',
    );
    return DetectorResult(
      kind: ModelKind.classifier,
      alert: smoothed > _tmAlertPercent,
      detail: '$name ${topPercent.round()}%',
    );
  }

  /// Center-crop, rotate upright and resize to 224x224 RGB bytes.
  Uint8List _toClassifierInput(CameraImage image, int rotation) {
    final input = Uint8List(_tmSize * _tmSize * 3);
    final side = image.width < image.height ? image.width : image.height;
    final left = (image.width - side) ~/ 2;
    final top = (image.height - side) ~/ 2;
    var n = 0;

    for (var row = 0; row < _tmSize; row++) {
      for (var col = 0; col < _tmSize; col++) {
        final u = col * side ~/ _tmSize;
        final v = row * side ~/ _tmSize;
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

        final rgb = _packedRgb(image, x, y);
        input[n++] = (rgb >> 16) & 0xFF;
        input[n++] = (rgb >> 8) & 0xFF;
        input[n++] = rgb & 0xFF;
      }
    }
    return input;
  }

  // ---- YOLO detector -------------------------------------------------------

  DetectorResult _runYolo(CameraImage image, int rotation) {
    final input = _toYoloInput(image, rotation);
    _interpreter!.run(input.buffer.asUint8List(), _yoloOut!);

    final detections = decodeYolo(
      out: _yoloOut![0],
      layout: _layout,
      labels: _labels,
      inputSize: _yoloSize,
      confThreshold: _yoloShowConfidence,
    );
    final strong = detections
        .where(
          (d) =>
              d.confidence >= _yoloAlertConfidence &&
              (_alertClasses.isEmpty || _alertClasses.contains(d.classId)),
        )
        .toList();

    // Two hits in the last few frames, so one stray frame doesn't beep.
    _hits.add(strong.isNotEmpty);
    if (_hits.length > _historySize) _hits.removeAt(0);
    final alert = _hits.where((h) => h).length >= 2;

    final top = strong.isNotEmpty
        ? strong.first
        : (detections.isNotEmpty ? detections.first : null);
    return DetectorResult(
      kind: ModelKind.yolo,
      alert: alert,
      detections: detections,
      detail: top == null
          ? null
          : '${top.label} ${(top.confidence * 100).round()}%',
    );
  }

  /// Whole frame (no crop), rotated upright and stretched to size x size,
  /// as float RGB in 0..1. Boxes from the model are then fractions of the
  /// upright frame, which is what the overlay needs.
  Float32List _toYoloInput(CameraImage image, int rotation) {
    final size = _yoloSize;
    final up = uprightSize(rotation, image.width, image.height);
    final input = Float32List(size * size * 3);
    var n = 0;
    for (var row = 0; row < size; row++) {
      final v = row * up.height ~/ size;
      for (var col = 0; col < size; col++) {
        final u = col * up.width ~/ size;
        final x = sourceX(u, v, rotation, image.width, image.height);
        final y = sourceY(u, v, rotation, image.width, image.height);
        final rgb = _packedRgb(image, x, y);
        input[n++] = ((rgb >> 16) & 0xFF) / 255.0;
        input[n++] = ((rgb >> 8) & 0xFF) / 255.0;
        input[n++] = (rgb & 0xFF) / 255.0;
      }
    }
    return input;
  }

  // ---- shared ---------------------------------------------------------------

  /// One camera pixel as 0xRRGGBB.
  int _packedRgb(CameraImage image, int x, int y) {
    final p0 = image.planes[0];
    if (Platform.isIOS) {
      final i = y * p0.bytesPerRow + x * 4; // BGRA
      return (p0.bytes[i + 2] << 16) | (p0.bytes[i + 1] << 8) | p0.bytes[i];
    }
    final pu = image.planes[1];
    final pv = image.planes[2];
    final uv = (y ~/ 2) * pu.bytesPerRow + (x ~/ 2) * pu.bytesPerPixel!;
    final luma = p0.bytes[y * p0.bytesPerRow + x];
    final cb = pu.bytes[uv] - 128;
    final cr = pv.bytes[uv] - 128;
    final r = (luma + 1.402 * cr).round().clamp(0, 255);
    final g = (luma - 0.344 * cb - 0.714 * cr).round().clamp(0, 255);
    final b = (luma + 1.772 * cb).round().clamp(0, 255);
    return (r << 16) | (g << 8) | b;
  }

  void close() {
    _interpreter?.close();
    _interpreter = null;
    _kind = null;
    _yoloOut = null;
    _history.clear();
    _hits.clear();
  }
}
