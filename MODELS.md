# Choosing the model

The app looks in `assets/` and picks the engine from what it finds. Rebuild
after changing files there (hot reload does not pick up new assets).

| File in `assets/` | What the app does |
|---|---|
| `yolo.tflite` (checked first) | YOLO detector. Blue boxes with `Label 87%` on the camera view. |
| `yolo_labels.txt` (optional) | One class name per line. Without it, a 1-class model is called "Deer" and others "Class 0, Class 1, ...". |
| `model.tflite` + `labels.txt` | Teachable Machine classifier (what the app did before). One label for the whole frame, no boxes. |
| `*.pt` | **Cannot run on a phone.** The app shows a message telling you to export it. |

If both `yolo.tflite` and `model.tflite` exist, YOLO wins. The engine is chosen
from the model's output shape, not its file name, so a YOLO export named
`model.tflite` works too.

## Using a `.pt` (Ultralytics) model

PyTorch files can't be loaded by Flutter. Export to TensorFlow Lite on a PC
first, using a Python 3.11 or 3.12 environment or Google Colab (the TensorFlow
export dependencies can be fussy on the newest Python):

```bash
pip install ultralytics
yolo export model=best.pt format=tflite imgsz=320
```

Then copy `best_saved_model/best_float32.tflite` to `assets/yolo.tflite`.

- Export **float32** (the default). int8 exports are rejected with a message.
- `imgsz=320` is much faster on a phone than the default 640. Use the same size
  you trained with if you can.
- Supported outputs: YOLOv8 / YOLO11 detection models, and NMS-free
  `[detections, 6]` exports.

Ultralytics models and code are AGPL-3.0 unless you buy a license. Check that
suits you before distributing the app.

## When it alerts

- **YOLO:** a deer box of 50%+ confidence in at least 2 of the last 4 frames.
  Boxes are drawn from 25% confidence. If no class is named "deer", any
  detection counts.
- **Teachable Machine:** the smoothed "Deer" score is above 75%. "Not Deer"
  never alerts.
