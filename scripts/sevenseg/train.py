"""Trains the seven-segment character detector (model.py) on the data made by generate.py.

Usage (see README.md):
  .venv/bin/python train.py --data ../../TrainingData/sevenseg --out ../../TrainingData/sevenseg/run \
      --epochs 36 --seed 7 [--max-minutes 9]

Training resumes from <out>/last.pt, so it can be run in several pieces (--max-minutes stops it
cleanly after the current epoch). The wall time of every piece is added up in <out>/log.json.
Evaluate only: train.py ... --eval-only (prints the validation metrics of <out>/best.pt, or of
--checkpoint).

Fine-tuning (US-002): --init <checkpoint> loads only the model weights of one of OUR OWN checkpoints
(TrainingData/sevenseg/run/best.pt); optimizer, epoch and log start fresh, so the warm-up + cosine
schedule starts again at --lr. --train-split / --val-split pick the sub folders of --data (several
val splits may be given; the best checkpoint is the one with the highest MEAN character accuracy).
"""

import argparse
import glob
import json
import math
import os
import random
import time
import warnings

import cv2
import numpy as np
import torch
import torch.nn.functional as F

from model import CLASS_NAMES, INPUT_SIZE, NUM_CLASSES, STRIDE, DeployNet, SevenSegmentNet, decode, parameter_count

GRID = INPUT_SIZE // STRIDE
MAX_OBJECTS = 32


# ---------------------------------------------------------------- data

def load_split(split_dir):
    """Decodes every image once into a uint8 cache (N,320,320,3 RGB) and reads the YOLO labels."""
    names = sorted(os.path.splitext(os.path.basename(p))[0] for p in glob.glob(os.path.join(split_dir, "images", "*.jpg")))
    cache = os.path.join(split_dir, "cache_rgb.npy")
    if os.path.exists(cache):
        images = np.load(cache, mmap_mode="r")
        assert images.shape[0] == len(names), "stale cache, delete " + cache
    else:
        print(f"decoding {len(names)} images of {split_dir} ...", flush=True)
        images = np.lib.format.open_memmap(cache + ".tmp.npy", mode="w+", dtype=np.uint8, shape=(len(names), INPUT_SIZE, INPUT_SIZE, 3))
        for i, n in enumerate(names):
            img = cv2.imread(os.path.join(split_dir, "images", n + ".jpg"), cv2.IMREAD_COLOR)
            images[i] = cv2.cvtColor(img, cv2.COLOR_BGR2RGB)
        images.flush()
        del images
        os.replace(cache + ".tmp.npy", cache)
        images = np.load(cache, mmap_mode="r")
    labels = np.zeros((len(names), MAX_OBJECTS, 5), np.float32)  # cls, cx, cy, w, h in px; cls -1 = none
    labels[:, :, 0] = -1
    for i, n in enumerate(names):
        with open(os.path.join(split_dir, "labels", n + ".txt")) as f:
            rows = [list(map(float, l.split())) for l in f if l.strip()]
        assert len(rows) <= MAX_OBJECTS
        for j, (c, x, y, w, h) in enumerate(rows):
            labels[i, j] = (c, x * INPUT_SIZE, y * INPUT_SIZE, w * INPUT_SIZE, h * INPUT_SIZE)
    return names, images, labels


def make_targets(labels):
    """labels (B,MAX,5) px -> heatmap (B,12,G,G), box targets (B,MAX,4), cell index (B,MAX), mask (B,MAX)."""
    lab = torch.from_numpy(labels)
    b, m, _ = lab.shape
    valid = lab[:, :, 0] >= 0
    cls = lab[:, :, 0].clamp(min=0).long()
    cx = lab[:, :, 1] / STRIDE
    cy = lab[:, :, 2] / STRIDE
    w = lab[:, :, 3] / STRIDE
    h = lab[:, :, 4] / STRIDE
    ix = cx.floor().clamp(0, GRID - 1)
    iy = cy.floor().clamp(0, GRID - 1)
    # Elliptical Gaussian centred on the peak cell (TTFNet style), at least half a cell wide.
    sx = (0.54 * w / 6).clamp(min=0.5)
    sy = (0.54 * h / 6).clamp(min=0.5)
    grid = torch.arange(GRID, dtype=torch.float32)
    gx = torch.exp(-((grid[None, None, :] - ix[..., None]) ** 2) / (2 * sx[..., None] ** 2))  # B,M,G
    gy = torch.exp(-((grid[None, None, :] - iy[..., None]) ** 2) / (2 * sy[..., None] ** 2))
    g = gy[..., :, None] * gx[..., None, :]  # B,M,G,G
    # max over objects of the same class in the same image
    rows = (torch.arange(b)[:, None] * NUM_CLASSES + cls)[valid]
    heat = torch.zeros(b * NUM_CLASSES, GRID * GRID)
    heat.index_reduce_(0, rows, g[valid].flatten(1), "amax", include_self=True)
    heat = heat.view(b, NUM_CLASSES, GRID, GRID)
    box = torch.stack([cx - ix, cy - iy, w, h], dim=-1)
    index = (iy * GRID + ix).long()
    return heat, box, index, valid.float()


def augment(x):
    """x float (B,3,H,W) 0..1 on device: random channel order, some greyscale, some inversion-free contrast."""
    b = x.shape[0]
    perm = torch.stack([torch.randperm(3) for _ in range(b)]).to(x.device)
    x = torch.gather(x, 1, perm[:, :, None, None].expand_as(x))
    grey = (torch.rand(b, 1, 1, 1, device=x.device) < 0.15).float()
    x = grey * x.mean(dim=1, keepdim=True).expand_as(x) + (1 - grey) * x
    gain = 0.75 + 0.5 * torch.rand(b, 1, 1, 1, device=x.device)
    bias = 0.15 * (torch.rand(b, 1, 1, 1, device=x.device) - 0.5)
    return ((x - 0.5) * gain + 0.5 + bias).clamp(0, 1)


# ---------------------------------------------------------------- loss

def focal_loss(logits, target):
    p = torch.sigmoid(logits).clamp(1e-4, 1 - 1e-4)
    pos = target.eq(1).float()
    neg = 1 - pos
    pos_loss = torch.log(p) * (1 - p) ** 2 * pos
    neg_loss = torch.log(1 - p) * p ** 2 * (1 - target) ** 4 * neg
    n = pos.sum().clamp(min=1)
    return -(pos_loss.sum() + neg_loss.sum()) / n


def loss_fn(logits, box_pred, heat, box, index, mask):
    lh = focal_loss(logits, heat)
    b = box_pred.shape[0]
    pred = box_pred.flatten(2).gather(2, index[:, None, :].expand(b, 4, index.shape[1])).permute(0, 2, 1)  # B,M,4
    n = mask.sum().clamp(min=1)
    l_off = (F.l1_loss(pred[..., :2], box[..., :2], reduction="none").sum(-1) * mask).sum() / n
    l_wh = (F.l1_loss(pred[..., 2:], box[..., 2:], reduction="none").sum(-1) * mask).sum() / n
    return lh + l_off + 0.1 * l_wh, (lh.item(), l_off.item(), l_wh.item())


# ---------------------------------------------------------------- evaluation

def match(preds, gts):
    """Greedy one-to-one match: a prediction matches an unmatched ground-truth box of the same class
    when its centre lies inside that box (grown by 1.5 px for tiny dots and minus signs)."""
    used = [False] * len(gts)
    tp = []
    for p in sorted(preds, key=lambda p: -p[1]):
        px, py = (p[2] + p[4]) / 2, (p[3] + p[5]) / 2
        best, best_d = -1, 1e9
        for j, g in enumerate(gts):
            if used[j] or int(g[0]) != p[0]:
                continue
            c, x, y, w, h = g
            if abs(px - x) <= w / 2 + 1.5 and abs(py - y) <= h / 2 + 1.5:
                d = (px - x) ** 2 + (py - y) ** 2
                if d < best_d:
                    best, best_d = j, d
        if best >= 0:
            used[best] = True
            tp.append(best)
    return tp, used


@torch.no_grad()
def evaluate(net, images, labels, device, threshold=0.3, batch=128):
    deploy = DeployNet(net).eval()
    gt_total = np.zeros(NUM_CLASSES)
    gt_found = np.zeros(NUM_CLASSES)
    pred_total = 0
    tp_total = 0
    exact = 0
    for s in range(0, len(images), batch):
        x = torch.from_numpy(np.ascontiguousarray(images[s:s + batch])).to(device).permute(0, 3, 1, 2).float() / 255
        heat, box = deploy(x)
        heat, box = heat.cpu(), box.cpu()
        for k in range(x.shape[0]):
            gts = [g for g in labels[s + k] if g[0] >= 0]
            preds = decode(heat[k], box[k], threshold)
            tp, used = match(preds, gts)
            for g, u in zip(gts, used):
                gt_total[int(g[0])] += 1
                gt_found[int(g[0])] += u
            pred_total += len(preds)
            tp_total += len(tp)
            exact += int(len(tp) == len(gts) == len(preds))
    n_gt = gt_total.sum()
    fp = pred_total - tp_total
    return {
        # correct characters / (all true characters + extra predicted characters)
        "char_accuracy": tp_total / (n_gt + fp),
        "char_recall": tp_total / n_gt,
        "char_precision": tp_total / max(pred_total, 1),
        "dot_recall": gt_found[10] / gt_total[10],
        "minus_recall": gt_found[11] / gt_total[11],
        "image_exact": exact / len(images),
        "per_class_recall": {CLASS_NAMES[c]: round(gt_found[c] / max(gt_total[c], 1), 4) for c in range(NUM_CLASSES)},
        "threshold": threshold,
    }


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--epochs", type=int, default=36)
    ap.add_argument("--batch", type=int, default=64)
    ap.add_argument("--lr", type=float, default=2e-3)
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--max-minutes", type=float, default=0, help="stop after the epoch that passes this (0 = no limit)")
    ap.add_argument("--eval-only", action="store_true")
    ap.add_argument("--checkpoint", help="with --eval-only: checkpoint to evaluate (default <out>/best.pt)")
    ap.add_argument("--init", help="start from the model weights of this checkpoint (no optimizer, no epoch)")
    ap.add_argument("--train-split", default="train")
    ap.add_argument("--val-split", nargs="+", default=["val"])
    ap.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    device = torch.device(args.device)
    vals = {name: load_split(os.path.join(args.data, name))[1:] for name in args.val_split}

    net = SevenSegmentNet().to(device)
    print("parameters:", parameter_count(net), flush=True)

    if args.eval_only:
        path = args.checkpoint or os.path.join(args.out, "best.pt")
        net.load_state_dict(torch.load(path, map_location=device, weights_only=False)["model"])
        print("checkpoint:", path, flush=True)
        for name, (val_images, val_labels) in vals.items():
            for t in (0.2, 0.3, 0.4):
                print(name, json.dumps(evaluate(net, val_images, val_labels, device, threshold=t)), flush=True)
        return

    _, train_images, train_labels = load_split(os.path.join(args.data, args.train_split))

    opt = torch.optim.AdamW(net.parameters(), lr=args.lr, weight_decay=1e-4)
    steps_per_epoch = len(train_images) // args.batch
    total_steps = steps_per_epoch * args.epochs
    warmup = steps_per_epoch

    def lr_at(step):
        if step < warmup:
            return args.lr * (step + 1) / warmup
        return args.lr * 0.5 * (1 + math.cos(math.pi * (step - warmup) / max(total_steps - warmup, 1)))

    start_epoch = 0
    log = {"seed": args.seed, "epochs": args.epochs, "batch": args.batch, "lr": args.lr, "train_seconds": 0.0, "history": [],
           "train_split": args.train_split, "val_splits": args.val_split, "init": args.init}
    best = -1.0
    last = os.path.join(args.out, "last.pt")
    if os.path.exists(last):
        ck = torch.load(last, map_location=device, weights_only=False)
        net.load_state_dict(ck["model"])
        opt.load_state_dict(ck["opt"])
        start_epoch = ck["epoch"] + 1
        log = ck["log"]
        best = ck["best"]
        print(f"resumed at epoch {start_epoch}", flush=True)
    elif args.init:
        net.load_state_dict(torch.load(args.init, map_location=device, weights_only=False)["model"])
        print(f"initialised from the model weights of {args.init}", flush=True)

    t_session = time.time()
    for epoch in range(start_epoch, args.epochs):
        t0 = time.time()
        # Same order for a given (seed, epoch), so a resumed run sees the same batches.
        rng = np.random.default_rng(args.seed * 1000 + epoch)
        torch.manual_seed(args.seed * 1000 + epoch)
        order = rng.permutation(len(train_images))
        net.train()
        sums = np.zeros(3)
        for i in range(steps_per_epoch):
            step = epoch * steps_per_epoch + i
            for g in opt.param_groups:
                g["lr"] = lr_at(step)
            idx = np.sort(order[i * args.batch:(i + 1) * args.batch])
            x = torch.from_numpy(np.ascontiguousarray(train_images[idx])).to(device).permute(0, 3, 1, 2).float() / 255
            x = augment(x)
            heat, box, index, mask = (t.to(device) for t in make_targets(train_labels[idx]))
            logits, box_pred = net(x)
            loss, parts = loss_fn(logits, box_pred, heat, box, index, mask)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(net.parameters(), 10.0)
            opt.step()
            sums += parts
            if i % 200 == 0:
                print(f"epoch {epoch} step {i}/{steps_per_epoch} heat {parts[0]:.3f} off {parts[1]:.3f} wh {parts[2]:.3f}", flush=True)
        all_metrics = {name: evaluate(net, vi, vl, device) for name, (vi, vl) in vals.items()}
        metrics = all_metrics[args.val_split[0]]
        dt = time.time() - t0
        log["train_seconds"] += dt
        entry = {"epoch": epoch, "seconds": round(dt, 1), "loss": (sums / steps_per_epoch).round(4).tolist(), **{k: v for k, v in metrics.items() if k != "per_class_recall"}}
        if len(vals) > 1:
            entry["val"] = {name: {k: v for k, v in m.items() if k != "per_class_recall"} for name, m in all_metrics.items()}
        log["history"].append(entry)
        print(json.dumps(entry), flush=True)
        score = float(np.mean([m["char_accuracy"] for m in all_metrics.values()]))
        if score > best:
            best = score
            torch.save({"model": net.state_dict(), "epoch": epoch, "metrics": all_metrics}, os.path.join(args.out, "best.pt"))
        torch.save({"model": net.state_dict(), "opt": opt.state_dict(), "epoch": epoch, "log": log, "best": best}, last + ".tmp")
        os.replace(last + ".tmp", last)
        with open(os.path.join(args.out, "log.json"), "w") as f:
            json.dump(log, f, indent=1)
        if args.max_minutes and time.time() - t_session > args.max_minutes * 60:
            print(f"stopping after epoch {epoch} (time limit); run again to resume", flush=True)
            return
    print(f"done; total training time {log['train_seconds'] / 60:.1f} min, best (mean) char accuracy {best:.4f}", flush=True)


if __name__ == "__main__":
    random.seed(0)
    warnings.filterwarnings("ignore", message="index_reduce")
    main()
