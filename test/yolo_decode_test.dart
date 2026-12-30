import 'package:deer_detector/frame_geometry.dart';
import 'package:deer_detector/yolo_decode.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a channels-first YOLO matrix [4 + classes, anchors] from boxes
/// given as (cx, cy, w, h, classId, score).
List<List<double>> matrix(
  List<(double, double, double, double, int, double)> boxes, {
  int classes = 2,
  int anchors = 20,
}) {
  final m = List.generate(4 + classes, (_) => List<double>.filled(anchors, 0));
  for (var i = 0; i < boxes.length; i++) {
    final (cx, cy, w, h, cls, score) = boxes[i];
    m[0][i] = cx;
    m[1][i] = cy;
    m[2][i] = w;
    m[3][i] = h;
    m[4 + cls][i] = score;
  }
  return m;
}

void main() {
  const labels = ['Deer', 'Fox'];

  group('yoloLayoutForShape', () {
    test('recognizes the common layouts', () {
      expect(yoloLayoutForShape([1, 84, 8400]), YoloLayout.channelsFirst);
      expect(yoloLayoutForShape([1, 5, 2100]), YoloLayout.channelsFirst);
      expect(yoloLayoutForShape([1, 8400, 84]), YoloLayout.channelsLast);
      expect(yoloLayoutForShape([1, 300, 6]), YoloLayout.endToEnd);
    });

    test('rejects classifier-style shapes', () {
      expect(yoloLayoutForShape([1, 2]), isNull);
      expect(yoloLayoutForShape([1, 3, 2]), isNull);
    });
  });

  group('decodeYolo', () {
    test('keeps the strongest of overlapping boxes of one class', () {
      final out = matrix([
        (0.5, 0.5, 0.4, 0.4, 0, 0.9),
        (0.51, 0.5, 0.4, 0.4, 0, 0.7),
      ]);
      final d = decodeYolo(
        out: out,
        layout: YoloLayout.channelsFirst,
        labels: labels,
        inputSize: 320,
      );
      expect(d, hasLength(1));
      expect(d.single.confidence, closeTo(0.9, 1e-9));
      expect(d.single.label, 'Deer');
      expect(d.single.box.left, closeTo(0.3, 1e-9));
      expect(d.single.box.bottom, closeTo(0.7, 1e-9));
    });

    test('keeps overlapping boxes of different classes', () {
      final out = matrix([
        (0.5, 0.5, 0.4, 0.4, 0, 0.9),
        (0.5, 0.5, 0.4, 0.4, 1, 0.8),
      ]);
      final d = decodeYolo(
        out: out,
        layout: YoloLayout.channelsFirst,
        labels: labels,
        inputSize: 320,
      );
      expect(d.map((x) => x.label).toList(), ['Deer', 'Fox']);
    });

    test('converts pixel coordinates to fractions', () {
      final out = matrix([(160.0, 160.0, 64.0, 128.0, 0, 0.9)]);
      final d = decodeYolo(
        out: out,
        layout: YoloLayout.channelsFirst,
        labels: labels,
        inputSize: 320,
      );
      expect(d.single.box.left, closeTo(0.4, 1e-9));
      expect(d.single.box.right, closeTo(0.6, 1e-9));
      expect(d.single.box.top, closeTo(0.3, 1e-9));
      expect(d.single.box.bottom, closeTo(0.7, 1e-9));
    });

    test('channels-last gives the same result as channels-first', () {
      final cf = matrix([(0.5, 0.5, 0.2, 0.2, 1, 0.6)]);
      final cl = List.generate(
        cf[0].length,
        (a) => List.generate(cf.length, (c) => cf[c][a]),
      );
      final a = decodeYolo(
        out: cf,
        layout: YoloLayout.channelsFirst,
        labels: labels,
        inputSize: 320,
      );
      final b = decodeYolo(
        out: cl,
        layout: YoloLayout.channelsLast,
        labels: labels,
        inputSize: 320,
      );
      expect(b.single.label, a.single.label);
      expect(b.single.box.left, closeTo(a.single.box.left, 1e-12));
    });

    test('drops low confidence boxes and copes with empty input', () {
      final low = matrix([(0.5, 0.5, 0.2, 0.2, 0, 0.1)]);
      expect(
        decodeYolo(
          out: low,
          layout: YoloLayout.channelsFirst,
          labels: labels,
          inputSize: 320,
        ),
        isEmpty,
      );
      expect(
        decodeYolo(
          out: const [],
          layout: YoloLayout.channelsFirst,
          labels: labels,
          inputSize: 320,
        ),
        isEmpty,
      );
    });

    test('reads NMS-free rows (x1, y1, x2, y2, score, class)', () {
      final d = decodeYolo(
        out: [
          [0.1, 0.1, 0.5, 0.6, 0.9, 0.0],
          [0.2, 0.2, 0.3, 0.3, 0.1, 1.0],
        ],
        layout: YoloLayout.endToEnd,
        labels: labels,
        inputSize: 320,
      );
      expect(d, hasLength(1));
      expect(d.single.label, 'Deer');
    });

    test('names unknown classes', () {
      final d = decodeYolo(
        out: matrix([(0.5, 0.5, 0.2, 0.2, 0, 0.9)]),
        layout: YoloLayout.channelsFirst,
        labels: const [],
        inputSize: 320,
      );
      expect(d.single.label, 'Class 0');
    });
  });

  group('frame geometry', () {
    // Rotates a grid clockwise, as an independent reference.
    List<List<int>> rotateCw(List<List<int>> g) {
      final h = g.length;
      final w = g[0].length;
      return List.generate(w, (r) => List.generate(h, (c) => g[h - 1 - c][r]));
    }

    for (final rotation in [0, 90, 180, 270]) {
      test('rotation $rotation maps upright pixels to sensor pixels', () {
        const w = 5;
        const h = 3;
        final src = List.generate(
          h,
          (y) => List.generate(w, (x) => y * 10 + x),
        );
        var expected = src;
        for (var i = 0; i < rotation ~/ 90; i++) {
          expected = rotateCw(expected);
        }
        final size = uprightSize(rotation, w, h);
        expect(expected.length, size.height);
        for (var v = 0; v < size.height; v++) {
          for (var u = 0; u < size.width; u++) {
            final x = sourceX(u, v, rotation, w, h);
            final y = sourceY(u, v, rotation, w, h);
            expect(src[y][x], expected[v][u]);
          }
        }
      });
    }
  });
}
