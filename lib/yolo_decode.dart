import 'detection.dart';

/// How an Ultralytics TFLite output tensor is laid out (batch dim removed).
enum YoloLayout {
  /// [4 + classes, anchors], e.g. [84, 8400]. The default for YOLOv8 / YOLO11.
  channelsFirst,

  /// [anchors, 4 + classes].
  channelsLast,

  /// [detections, 6] = x1, y1, x2, y2, score, class. NMS-free exports.
  endToEnd,
}

/// Works out the layout from the full output shape, or null if it isn't a
/// YOLO-style output.
YoloLayout? yoloLayoutForShape(List<int> shape) {
  if (shape.length != 3) return null;
  final a = shape[1];
  final b = shape[2];
  if (a < b) return a >= 5 ? YoloLayout.channelsFirst : null;
  if (b == 6) return YoloLayout.endToEnd;
  return b >= 5 ? YoloLayout.channelsLast : null;
}

String _name(List<String> labels, int id) =>
    id >= 0 && id < labels.length ? labels[id] : 'Class $id';

double _clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

NormBox _box(double l, double t, double r, double b) =>
    NormBox(_clamp01(l), _clamp01(t), _clamp01(r), _clamp01(b));

double _iou(NormBox a, NormBox b) {
  final w =
      (a.right < b.right ? a.right : b.right) -
      (a.left > b.left ? a.left : b.left);
  final h =
      (a.bottom < b.bottom ? a.bottom : b.bottom) -
      (a.top > b.top ? a.top : b.top);
  if (w <= 0 || h <= 0) return 0;
  final inter = w * h;
  final union = a.area + b.area - inter;
  return union <= 0 ? 0 : inter / union;
}

/// Greedy per-class non-max suppression. [sorted] must be highest score first.
List<Detection> nonMaxSuppression(List<Detection> sorted, double iouThreshold) {
  final kept = <Detection>[];
  for (final d in sorted) {
    var keep = true;
    for (final k in kept) {
      if (k.classId == d.classId && _iou(k.box, d.box) > iouThreshold) {
        keep = false;
        break;
      }
    }
    if (keep) kept.add(d);
  }
  return kept;
}

/// Turns a raw YOLO output matrix into boxes.
///
/// [out] is the output tensor with the batch dimension removed. Coordinates
/// may be normalized (0..1, what Ultralytics TFLite exports produce) or in
/// pixels of the [inputSize] square; pixels are detected and converted.
/// Returned boxes are normalized to the full (stretched) input frame.
List<Detection> decodeYolo({
  required List<List<double>> out,
  required YoloLayout layout,
  required List<String> labels,
  required int inputSize,
  double confThreshold = 0.25,
  double iouThreshold = 0.45,
  int maxCandidates = 100,
}) {
  final candidates = <Detection>[];

  if (layout == YoloLayout.endToEnd) {
    for (final row in out) {
      if (row.length < 6) continue;
      final score = row[4];
      if (score < confThreshold) continue;
      final k = row.take(4).any((v) => v > 1.5) ? 1.0 / inputSize : 1.0;
      final id = row[5].round();
      candidates.add(
        Detection(
          classId: id,
          label: _name(labels, id),
          confidence: score,
          box: _box(row[0] * k, row[1] * k, row[2] * k, row[3] * k),
        ),
      );
    }
    candidates.sort((a, b) => b.confidence.compareTo(a.confidence));
    return candidates.length > maxCandidates
        ? candidates.sublist(0, maxCandidates)
        : candidates;
  }

  if (out.isEmpty || out[0].isEmpty) return const [];
  final first = layout == YoloLayout.channelsFirst;
  final channels = first ? out.length : out[0].length;
  final anchors = first ? out[0].length : out.length;
  final classes = channels - 4;
  if (classes < 1) return const [];

  double at(int c, int a) => first ? out[c][a] : out[a][c];

  for (var i = 0; i < anchors; i++) {
    var best = 0;
    var bestScore = at(4, i);
    for (var c = 1; c < classes; c++) {
      final s = at(4 + c, i);
      if (s > bestScore) {
        bestScore = s;
        best = c;
      }
    }
    if (bestScore < confThreshold) continue;

    final cx = at(0, i);
    final cy = at(1, i);
    final w = at(2, i);
    final h = at(3, i);
    final k = (cx > 1.5 || cy > 1.5 || w > 1.5 || h > 1.5)
        ? 1.0 / inputSize
        : 1.0;
    candidates.add(
      Detection(
        classId: best,
        label: _name(labels, best),
        confidence: bestScore,
        box: _box(
          (cx - w / 2) * k,
          (cy - h / 2) * k,
          (cx + w / 2) * k,
          (cy + h / 2) * k,
        ),
      ),
    );
  }

  candidates.sort((a, b) => b.confidence.compareTo(a.confidence));
  final top = candidates.length > maxCandidates
      ? candidates.sublist(0, maxCandidates)
      : candidates;
  return nonMaxSuppression(top, iouThreshold);
}
