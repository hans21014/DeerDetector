/// Shared result types. Plain Dart (no Flutter imports) so they can be
/// unit-tested anywhere.

/// Which kind of model is loaded.
enum ModelKind {
  /// Teachable Machine image classifier: one label for the whole frame.
  classifier,

  /// YOLO (Ultralytics) detector: boxes with a label and confidence each.
  yolo,
}

/// A box in normalized (0..1) coordinates of the upright camera frame.
class NormBox {
  const NormBox(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get area => width <= 0 || height <= 0 ? 0 : width * height;
}

class Detection {
  const Detection({
    required this.classId,
    required this.label,
    required this.confidence,
    required this.box,
  });

  final int classId;
  final String label;

  /// 0..1
  final double confidence;
  final NormBox box;
}

class DetectorResult {
  const DetectorResult({
    required this.kind,
    required this.alert,
    this.detections = const [],
    this.detail,
  });

  final ModelKind kind;
  final bool alert;

  /// YOLO only: every box to draw this frame.
  final List<Detection> detections;

  /// Short text for the status panel, e.g. "Deer 87%".
  final String? detail;
}

/// The model files are present but cannot be used. The message is shown to
/// the person, so keep it short and say what to do.
class ModelProblem implements Exception {
  const ModelProblem(this.message);

  final String message;

  @override
  String toString() => 'ModelProblem: $message';
}
