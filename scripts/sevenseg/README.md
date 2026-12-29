# Seven-segment character detector

A small detector trained from scratch for this project. It finds every character on a seven-segment
display: `0`–`9`, `.` and `-` (12 classes). Code and weights belong to this project. No Ultralytics
code (AGPL) and no pretrained weights are used. The training data is synthetic (`generate.py`).

## Files

| File | What it does |
| --- | --- |
| `setup.sh`, `requirements.txt` | make the git-ignored `.venv` (Python 3.12, pinned packages) |
| `generate.py`, `preview.py` | synthetic training data (US-002) |
| `model.py` | network, Core ML wrapper (`DeployNet`) and reference decoder (`decode`) |
| `train.py` | training and validation metrics |
| `export_coreml.py` | Core ML conversion plus a PyTorch vs Core ML check |

The model is committed at `ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage` (see the
exception in `.gitignore`). No download script can rebuild it. Xcode compiles it to
`SevenSegmentDetector.mlmodelc` at the root of the app bundle.

## Model

- **Architecture**: single-stage, anchor-free, CenterNet style. A ResNet-like backbone (strides 2–32,
  plain 3×3 conv + BN + ReLU residual blocks) feeds a small FPN that upsamples to stride 4. Two heads
  sit on top: a per-class centre heatmap (12 channels) and a box head (offset x, offset y, width,
  height).
- **Parameters**: 2,580,440 (limit 3M).
- **Input**: fixed **320×320 RGB**, values 0…1. RGB was chosen over greyscale because some displays
  are blue or green LEDs on black, and colour costs almost nothing in the first layer. Photos must
  be **letterboxed**: scale the longer side to 320 px, keep the aspect ratio, and pad with **grey 114**
  (the same as `generate.py`).
- **Outputs** (Float32, stride 4, 80×80 cells):
  - `heatmap` 1×12×80×80: class score 0…1. Peak filtering (3×3 max) is already done inside the
    model, so a cell that is not a local maximum is 0. Class index: 0–9 = digit, 10 = `.`, 11 = `-`.
  - `box` 1×4×80×80: `(ox, oy, w, h)` in cells. For a peak at (row, col), the centre is
    `((col + ox) * 4, (row + oy) * 4)` px and the size is `(w * 4, h * 4)` px, in the 320×320 input.
- **Decoding** (`model.decode`; the Swift decoder must do the same):
  1. Take every cell with score ≥ **0.3**, highest first.
  2. One digit per place: drop a **digit** whose centre lies inside the box of a digit already kept,
     or whose box contains that kept digit's centre. `.` and `-` are never suppressed this way,
     because a dot sits right next to a digit.
- **Size**: 5.2 MB as a float16 ML program (limit 10 MB). Minimum deployment target iOS 17.

## Training

```sh
scripts/sevenseg/setup.sh
cd scripts/sevenseg
.venv/bin/python generate.py --split train --count 20000 --seed 1
.venv/bin/python generate.py --split val --count 2000 --seed 2
.venv/bin/python train.py --data ../../TrainingData/sevenseg --out ../../TrainingData/sevenseg/run --epochs 36 --seed 7
.venv/bin/python train.py --data ../../TrainingData/sevenseg --out ../../TrainingData/sevenseg/run --eval-only
.venv/bin/python export_coreml.py --checkpoint ../../TrainingData/sevenseg/run/best.pt \
    --out ../../ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage \
    --check-images ../../TrainingData/sevenseg/val/images --check-count 50
```

- **`--lcd-thin`** (default 0.35): share of Mitutoyo-style indicator LCDs (thin italic segments with
  clear gaps, yellowish/greenish-grey panel in a dark round or rounded case, thin long minus, small
  low decimal point, unlabelled unit text or mark on the right, 30 % blur, 30 % moire). The choice
  and the image use their own random streams, so `--lcd-thin 0` gives byte-identical output to the
  generator before this style existed; the 20k/2k sets above were made that way (their meta.json has
  no `lcd_thin` key, which counts as 0). Check: `generate.py --split lcd_thin_preview --count 20
  --seed 5 --lcd-thin 1`, then `preview.py`.
- **Fine-tuning** (US-002): `--init <checkpoint>` loads only the model weights of one of our own
  checkpoints (never a downloaded `.pt`); optimizer, epoch and log start fresh. `--train-split` and
  `--val-split` (several allowed; best = highest mean character accuracy) pick sub folders of
  `--data`; `--eval-only --checkpoint X` evaluates any checkpoint on every `--val-split`. The run
  tried on 2026-12-30 (NOT shipped, see progress.txt):
  ```sh
  .venv/bin/python generate.py --split train_ft --count 12000 --seed 11 --lcd-thin 0.35
  .venv/bin/python generate.py --split val_lcd --count 1000 --seed 12 --lcd-thin 1
  .venv/bin/python train.py --data ../../TrainingData/sevenseg --out ../../TrainingData/sevenseg/run-ft \
      --init ../../TrainingData/sevenseg/run/best.pt --train-split train_ft --val-split val val_lcd \
      --epochs 8 --lr 2e-4 --seed 17 --max-minutes 6
  ```
  Measure a candidate in Swift before replacing the app's model with
  `TEST_RUNNER_SEVENSEG_MODEL=/tmp/x/SevenSegmentDetector.mlpackage TEST_RUNNER_SEVENSEG_MEASURE=1`
  (`measuresTaskPhotos`, `measuresReferencePhotos`).
- **Seed 7**: it fixes the batch order and augmentation per epoch. MPS is not bit-for-bit
  deterministic, so a rerun gives close numbers, not identical weights.
- AdamW, lr 2e-3 (1 warm-up epoch, then cosine to 0), weight decay 1e-4, batch 64, 36 epochs.
- Loss: CenterNet focal loss on the heatmap, with an elliptical Gaussian per character
  (σ = 0.54·size/6, at least 0.5 cell). L1 on the offset, and 0.1 × L1 on the size.
- Augmentation (on the GPU): random RGB channel order, 15% greyscale, contrast 0.75–1.25, and a
  small brightness shift.
- `--max-minutes N` stops after the current epoch, and the next run resumes from `last.pt`. The time
  of every piece is added to `log.json`.
- The first run decodes the JPEGs once into `TrainingData/sevenseg/<split>/cache_rgb.npy`
  (about 6 GB for train, git-ignored).
- **Time**: 60.7 min of training on an Apple M3 Max (MPS), about 100 s per epoch (limit 2 h).

## Validation (synthetic val set, 2,000 images, seed 2)

The checkpoint is the one with the best character accuracy on val (epoch 33 of 36). The last epoch
scores 98.41%, so choosing the best epoch on val adds very little. Threshold 0.3.

| Metric | PyTorch | Core ML (float16) | Target |
| --- | --- | --- | --- |
| Character accuracy | 98.47% | 98.46% | ≥ 98% |
| Decimal point recall | 97.49% | 97.49% | ≥ 97% |
| Minus recall | 99.56% | 99.56% | ≥ 97% |
| Character recall / precision | 99.06% / 99.40% | 99.06% / 99.39% | |
| Images with every character right | 96.05% | 96.05% | |

Character accuracy = matched characters / (true characters + extra detections). A detection matches
a true character of the same class when its centre lies inside that character's box (grown by 1.5 px).
Each true character can be matched once.

`export_coreml.py` compares PyTorch and Core ML on 50 val images: the same detections on all 50,
largest score difference 0.005, centre difference 0.00 px, size difference 0.04 px.

## Reading whole photos (`SevenSegmentReader`, GaugeCore)

`SevenSegmentReader(detector: SevenSegmentDetector(modelURL:)).read(_:)` searches the whole photo
and overlapping tiles, groups digits into clusters, picks the best cluster, and looks at it again
in a close-up. Dark LED displays are looked at with grey pixels darkened first, because unlit grey
segments otherwise turn every digit into an 8. See the doc comment of `SevenSegmentReader` for the
rules.

Measured with `TEST_RUNNER_SEVENSEG_MEASURE=1` (`SevenSegmentMeasurementTests`), Release, M3 Max:

| Set | Result |
| --- | --- |
| 14 seven-segment photos of `SimulationImages` (main line equals the answer) | 11 / 14 (78.6%) |
| Synthetic val, one-line displays (text exactly right) | 1601 / 1723 (92.9%) |
| Synthetic val, two-line displays (one line exactly right) | 262 / 277 (94.6%) |
| Synthetic val, model + decoder on the whole image only (all lines) | 1923 / 2000 (96.2%) |
| Time per photo, including JPEG decoding | mean 0.066 s, max 0.097 s |

The rules were tuned on these same 14 photos (there is no other set of real displays), so expect
less on new photos. Wrong: sevenseg-07 (unlit segments and building windows), sevenseg-08 (the
minus is a printed "MINUS" mark, not a segment), sevenseg-10 (two numbers on one row).

## Known limits

- Synthetic data only. On real photos the reader's search and close-up are needed (see above);
  the model alone on a whole letterboxed photo also finds other printing on the device.
- Rows are capped at 6 digits in the training data. Letters, colons, units and dot-matrix displays
  are not recognised.
