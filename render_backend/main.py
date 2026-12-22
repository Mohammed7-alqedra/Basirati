from inference import generate_depth_map
import numpy as np

INPUT_SIZE = 256
INSET_RATIO = 0.20

def calculate_median_depth(depth_map, bbox, inset_ratio=INSET_RATIO):
    height, width = depth_map.shape[:2]
    x1, y1, x2, y2 = map(int, bbox)

    x1 = max(0, min(x1, width))
    x2 = max(0, min(x2, width))
    y1 = max(0, min(y1, height))
    y2 = max(0, min(y2, height))

    if x2 <= x1 or y2 <= y1:
        raise ValueError("Invalid bounding box.")

    inset_x = int((x2 - x1) * inset_ratio)
    inset_y = int((y2 - y1) * inset_ratio)

    region = depth_map[
        y1 + inset_y:y2 - inset_y,
        x1 + inset_x:x2 - inset_x
    ]

    if region.size == 0:
        region = depth_map[y1:y2, x1:x2]

    valid = region[np.isfinite(region) & (region > 0)]

    if valid.size == 0:
        raise ValueError("No valid depth values found.")

    return float(np.median(valid))

print("Median depth function ready")

SCALE_FACTOR = 0.5087  # Recalibrated (0.5328 * 23.78 / 24.9087) from 8 measured objects (least-squares) so readings best match real distances
OFFSET = 0.0

def calibrate_distance(raw_depth, scale=SCALE_FACTOR, offset=OFFSET):
    # The Metric Depth Anything model outputs direct distance, but requires global scaling.
    calibrated_distance = (raw_depth * scale) + offset
    return float(max(0.0, calibrated_distance))

print("Calibration loaded successfully!")
print("Scale Factor:", SCALE_FACTOR)
print("Offset:", OFFSET)

def fit_calibration(raw_depths, actual_distances):
    """
    Calculate calibration slope and intercept
    from raw depth values and actual measured distances.
    """
    import numpy as np
    raw_depths = np.asarray(raw_depths, dtype=np.float64)
    actual_distances = np.asarray(actual_distances, dtype=np.float64)

    if len(raw_depths) != len(actual_distances):
        raise ValueError("Both lists must have the same length.")

    if len(raw_depths) < 2:
        raise ValueError("At least two calibration samples are required.")

    slope, intercept = np.polyfit(
        raw_depths,
        actual_distances,
        1
    )

    print("Slope:", slope)
    print("Intercept:", intercept)

    return float(slope), float(intercept)

print("Calibration fitting function is ready!")

def estimate_distance(depth_map, bbox, scale, offset):
    raw_depth = calculate_median_depth(depth_map, bbox)
    calibrated = calibrate_distance(raw_depth, scale, offset)
    return {
        "raw_depth_m": raw_depth,
        "calibrated_distance_m": calibrated
    }


def process_detection(image_bgr, bbox, scale, offset):
    depth_map = generate_depth_map(image_bgr)
    return estimate_distance(depth_map, bbox, scale, offset)

print("Distance estimation pipeline is ready!")

import numpy as np

def normalize_bbox_to_pixels(det, img_w, img_h):
    """
    Accepts either:
      - Flutter Detection format (normalized 0..1): {"left": ..., "top": ..., "right": ..., "bottom": ...}
      - Pixel bbox list/tuple: {"bbox": [x1, y1, x2, y2]}
    Returns (x1, y1, x2, y2) clamped to image bounds.
    """
    if all(k in det for k in ("left", "top", "right", "bottom")):
        l, t, r, b = float(det["left"]), float(det["top"]), float(det["right"]), float(det["bottom"])
        if max(abs(l), abs(t), abs(r), abs(b)) <= 1.5:
            x1, y1 = int(round(l * img_w)), int(round(t * img_h))
            x2, y2 = int(round(r * img_w)), int(round(b * img_h))
        else:
            x1, y1, x2, y2 = int(round(l)), int(round(t)), int(round(r)), int(round(b))
    elif "bbox" in det and len(det["bbox"]) == 4:
        x1, y1, x2, y2 = [int(round(v)) for v in det["bbox"]]
    else:
        raise ValueError(f"Unsupported bounding box format: {det}")

    x1 = max(0, min(img_w - 1, x1))
    y1 = max(0, min(img_h - 1, y1))
    x2 = max(x1 + 1, min(img_w, x2))
    y2 = max(y1 + 1, min(img_h, y2))
    return (x1, y1, x2, y2)


def estimate_distances_for_boxes(image_bgr, incoming_detections):
    """
    Runs ONLY Depth Anything V2 on image_bgr and attaches distance estimates
    to the bounding boxes already detected on-device by the Flutter app.
    """
    if image_bgr is None:
        raise ValueError("Input image is empty.")

    if not incoming_detections:
        return [], None

    img_h, img_w = image_bgr.shape[:2]
    depth_map = generate_depth_map(image_bgr)

    results = []
    for det in incoming_detections:
        bbox_px = normalize_bbox_to_pixels(det, img_w, img_h)
        try:
            dist_info = estimate_distance(depth_map, bbox_px, SCALE_FACTOR, OFFSET)
            raw_depth_m = dist_info["raw_depth_m"]
            calibrated_m = dist_info["calibrated_distance_m"]
        except ValueError:
            raw_depth_m = None
            calibrated_m = None

        item = dict(det)
        item["bbox_px"] = list(bbox_px)
        item["raw_depth_m"] = round(float(raw_depth_m), 3) if raw_depth_m is not None else None
        item["calibrated_distance_m"] = round(float(calibrated_m), 2) if calibrated_m is not None else None
        results.append(item)

    return results, depth_map

print("Depth-only bounding box distance estimator is ready!")

import cv2
import numpy as np

def check_camera_visibility(frame, dark_thresh=35.0, blur_laplacian_thresh=15.0, edge_std_thresh=12.0, shake_laplacian_thresh=60.0):
    """
    Check frame brightness and texture variance to detect if the camera is
    in the dark, physically blocked/covered, or shaking (motion blur).
    """
    gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
    mean_brightness = float(np.mean(gray))
    std_brightness = float(np.std(gray))
    laplacian_var = float(cv2.Laplacian(gray, cv2.CV_64F).var())

    is_dark = mean_brightness < dark_thresh
    is_blocked = (std_brightness < edge_std_thresh) and (laplacian_var < blur_laplacian_thresh)
    is_shaky = (not is_dark) and (not is_blocked) and (laplacian_var < shake_laplacian_thresh)

    status = "ok"
    warning_message = None
    if is_dark:
        status = "dark"
        warning_message = "Camera environment is too dark."
    elif is_blocked:
        status = "blocked"
        warning_message = "Camera lens appears blocked or covered."
    elif is_shaky:
        status = "shaky"
        warning_message = "Camera is shaking. Please hold steady."

    return {
        "status": status,
        "is_dark": is_dark,
        "is_blocked": is_blocked,
        "is_shaky": is_shaky,
        "mean_brightness": round(mean_brightness, 2),
        "laplacian_var": round(laplacian_var, 2),
        "warning_message": warning_message,
    }

import time
from collections import deque

# --- 1. Spatial Direction (Left / Center / Right) ---
def get_spatial_direction(bbox_px, img_w):
    x1, _, x2, _ = bbox_px
    center_x_ratio = ((x1 + x2) / 2.0) / float(max(1, img_w))
    if center_x_ratio < 0.35:
        return "left"
    elif center_x_ratio > 0.65:
        return "right"
    return "center"


# --- 2. Priority, Danger Tiers & Proximity Levels (with Car Thresholds) ---
TIER_PRIORITY = {"critical": 0, "warning": 1, "info": 2, "unknown": 3}
CAR_LABELS = {"car", "truck", "bus", "vehicle"}

# Distance thresholds in meters (near / medium; anything beyond medium is far)
DISTANCE_THRESHOLDS = {
    "indoor":  {"near": 1.5, "medium": 2.0},   # Dec 23: warning is 1.5-2 m (was 3.0)
    "outdoor": {"near": 2.0, "medium": 5.0},
}
DEFAULT_ENVIRONMENT = "indoor"

def get_distance_thresholds(environment=DEFAULT_ENVIRONMENT):
    return DISTANCE_THRESHOLDS.get(str(environment or "").strip().lower(), DISTANCE_THRESHOLDS[DEFAULT_ENVIRONMENT])

def classify_proximity_level(distance_m, label=None, environment=DEFAULT_ENVIRONMENT):
    if distance_m is None:
        return "unknown"
    is_car = str(label or "").lower() in CAR_LABELS
    if is_car:
        if distance_m <= 3.0:
            return "near"
        elif distance_m <= 6.0:
            return "medium"
        return "far"
    else:
        thresholds = get_distance_thresholds(environment)
        if distance_m <= thresholds["near"]:
            return "near"
        elif distance_m <= thresholds["medium"]:
            return "medium"
        return "far"

def classify_danger_tier(distance_m, direction="center", label=None, environment=DEFAULT_ENVIRONMENT):
    if distance_m is None:
        return "unknown"
    is_car = str(label or "").lower() in CAR_LABELS
    if is_car:
        if distance_m <= 3.0 or (direction == "center" and distance_m <= 4.0):
            return "critical"
        elif distance_m <= 6.0:
            return "warning"
        return "info"
    # Near = dangerous (critical, triggers vibration), medium = warning, far = info
    thresholds = get_distance_thresholds(environment)
    if distance_m <= thresholds["near"]:
        return "critical"
    elif distance_m <= thresholds["medium"]:
        return "warning"
    return "info"


# --- 3. Natural Spoken Alerts ---
def generate_spoken_alert(label, distance_m, direction, tier):
    if distance_m is None:
        return None
    clean_label = str(label or "object").replace("_", " ").strip().capitalize()
    dist_str = f"{distance_m:.1f} meters" if distance_m >= 1.0 else f"{int(round(distance_m * 100))} centimeters"

    if direction == "center":
        loc_phrase = "directly ahead"
    elif direction == "left":
        loc_phrase = "to your left"
    else:
        loc_phrase = "to your right"

    if tier == "critical":
        return f"Caution! {clean_label} {dist_str} {loc_phrase}."
    elif tier == "warning":
        return f"{clean_label} {dist_str} {loc_phrase}."
    else:
        return f"{clean_label} ahead, {dist_str} {loc_phrase}."


# --- 4. Object Tracking, EMA Distance Smoothing, 2/3-Frame Confirmation & 5s Cooldown ---
def _compute_iou(box_a, box_b):
    ax1, ay1, ax2, ay2 = box_a
    bx1, by1, bx2, by2 = box_b
    ix1, iy1 = max(ax1, bx1), max(ay1, by1)
    ix2, iy2 = min(ax2, bx2), min(ay2, by2)
    inter = max(0, ix2 - ix1) * max(0, iy2 - iy1)
    if inter == 0:
        return 0.0
    area_a = max(1, (ax2 - ax1) * (ay2 - ay1))
    area_b = max(1, (bx2 - bx1) * (by2 - by1))
    return inter / float(area_a + area_b - inter)


class ObjectTracker:
    def __init__(self, ema_alpha=0.45, cooldown_sec=5.0, max_stale_sec=3.0, iou_thresh=0.25):
        self.ema_alpha = ema_alpha
        self.cooldown_sec = cooldown_sec
        self.max_stale_sec = max_stale_sec
        self.iou_thresh = iou_thresh
        self.tracks = {}
        self.next_track_id = 1
        self.frame_count = 0

    def reset(self):
        self.tracks.clear()
        self.next_track_id = 1
        self.frame_count = 0

    def update_and_analyze(self, enriched_detections, img_w, environment=DEFAULT_ENVIRONMENT):
        now = time.time()
        self.frame_count += 1
        # Remove stale tracks
        stale_ids = [tid for tid, t in self.tracks.items() if (now - t["last_seen"]) > self.max_stale_sec]
        for tid in stale_ids:
            del self.tracks[tid]

        used_track_ids = set()
        analyzed = []

        for det in enriched_detections:
            bbox_px = det["bbox_px"]
            label = str(det.get("label", "object")).lower()
            cal_dist = det.get("calibrated_distance_m")
            direction = get_spatial_direction(bbox_px, img_w)

            # Match existing track with same label and highest IoU
            best_tid = None
            best_iou = self.iou_thresh
            for tid, trk in self.tracks.items():
                if tid in used_track_ids or trk["label"] != label:
                    continue
                iou = _compute_iou(bbox_px, trk["bbox_px"])
                if iou >= best_iou:
                    best_iou = iou
                    best_tid = tid

            if best_tid is not None:
                trk = self.tracks[best_tid]
                used_track_ids.add(best_tid)
                prev_dist = trk["smoothed_distance_m"]
                if cal_dist is not None and prev_dist is not None:
                    smoothed_dist = (self.ema_alpha * cal_dist) + ((1.0 - self.ema_alpha) * prev_dist)
                else:
                    smoothed_dist = cal_dist if cal_dist is not None else prev_dist
                trk["bbox_px"] = bbox_px
                trk["smoothed_distance_m"] = smoothed_dist
                trk["last_seen"] = now
                trk["seen_frames"].append(self.frame_count)
                track_id = best_tid
            else:
                track_id = self.next_track_id
                self.next_track_id += 1
                smoothed_dist = cal_dist
                self.tracks[track_id] = {
                    "label": label,
                    "bbox_px": bbox_px,
                    "smoothed_distance_m": smoothed_dist,
                    "last_seen": now,
                    "last_announced": 0.0,
                    "last_tier": "unknown",
                    "seen_frames": deque([self.frame_count], maxlen=3),
                }
                used_track_ids.add(track_id)

            trk = self.tracks[track_id]
            # Confirm object if seen in at least 2 of the last 3 frames
            hits_in_last_3 = sum(1 for f in trk["seen_frames"] if f >= self.frame_count - 2)
            is_confirmed = hits_in_last_3 >= 2

            smoothed_rounded = round(float(smoothed_dist), 2) if smoothed_dist is not None else None
            proximity = classify_proximity_level(smoothed_rounded, label, environment)
            tier = classify_danger_tier(smoothed_rounded, direction, label, environment)
            alert_text = generate_spoken_alert(det.get("label", "object"), smoothed_rounded, direction, tier)

            # Cooldown check (requires 2/3-frame confirmation; bypass cooldown if escalated to critical)
            time_since_alert = now - trk["last_announced"]
            escalated_to_critical = (tier == "critical" and trk["last_tier"] != "critical")
            should_announce = is_confirmed and bool(alert_text) and (time_since_alert >= self.cooldown_sec or escalated_to_critical)
            should_vibrate = is_confirmed and (tier == "critical")

            if should_announce:
                trk["last_announced"] = now
                trk["last_tier"] = tier

            item = dict(det)
            item["track_id"] = track_id
            item["smoothed_distance_m"] = smoothed_rounded
            item["proximity_level"] = proximity
            item["direction"] = direction
            item["danger_tier"] = tier
            item["is_confirmed"] = is_confirmed
            item["should_vibrate"] = should_vibrate
            item["should_announce"] = should_announce
            item["spoken_alert"] = alert_text
            analyzed.append(item)

        # Sort by danger tier (critical -> warning -> info), then closest distance
        analyzed.sort(key=lambda d: (
            TIER_PRIORITY.get(d["danger_tier"], 3),
            d["smoothed_distance_m"] if d["smoothed_distance_m"] is not None else 999.0
        ))

        spoken_alerts = [d["spoken_alert"] for d in analyzed if d["should_announce"] and d["spoken_alert"]]
        top_alert = spoken_alerts[0] if spoken_alerts else None
        return analyzed, spoken_alerts, top_alert


scene_tracker = ObjectTracker(ema_alpha=0.45, cooldown_sec=5.0)
print("Navigation intelligence (EMA smoothing, spatial direction, proximity & car thresholds, 2/3-frame confirmation, 5s cooldown, vibration flag, spoken alerts) is ready!")

from fastapi import FastAPI, UploadFile, File, Form, HTTPException
from fastapi.responses import JSONResponse
from fastapi.concurrency import run_in_threadpool
from fastapi.middleware.cors import CORSMiddleware
from PIL import Image, ImageOps
import io
import json
import time
import threading
import cv2
import numpy as np

MAX_FRAME_DIM = 640
processing_lock = threading.Lock()
total_frames_processed = 0
total_processing_time = 0.0
_BILINEAR = getattr(Image, "Resampling", Image).BILINEAR

def decode_phone_image(image_bytes, max_dim=MAX_FRAME_DIM):
    try:
        pil_img = Image.open(io.BytesIO(image_bytes))
        pil_img = ImageOps.exif_transpose(pil_img).convert("RGB")
        w, h = pil_img.size
        longest = max(w, h)
        if longest > max_dim:
            scale = max_dim / float(longest)
            pil_img = pil_img.resize((int(w * scale), int(h * scale)), _BILINEAR)
        rgb = np.array(pil_img)
        return cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    except Exception as e:
        raise ValueError(f"Failed to decode image: {e}")

app = FastAPI(title="Depth Anything V2 — Depth-Only API")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

@app.get("/health")
def health():
    avg_ms = (total_processing_time / total_frames_processed * 1000.0) if total_frames_processed > 0 else 0.0
    return {
        "status": "ok",
        "depth_model": "Depth-Anything-V2-Metric-Hypersim-Small",
        "yolo_in_colab": False,
        "active_tracks": len(scene_tracker.tracks),
        "frames_processed": total_frames_processed,
        "avg_latency_ms": round(avg_ms, 1),
    }

@app.post("/reset-tracker")
def reset_tracker():
    with processing_lock:
        scene_tracker.reset()
    return {"status": "tracker_reset"}

@app.post("/estimate-depth")
async def estimate_depth_endpoint(
    file: UploadFile = File(...),
    detections: str = Form("[]"),
    environment: str = Form("indoor")
):
    """
    Accepts:
      - file: camera image (JPEG/PNG)
      - detections: JSON array of bounding boxes from the Flutter app's on-device YOLO, e.g.:
        [{"classId": 0, "label": "person", "score": 0.87, "left": 0.2, "top": 0.1, "right": 0.6, "bottom": 0.9, "isObstacle": true}]
      - environment: "indoor" (near 1.5m / medium 3m) or "outdoor" (near 2m / medium 5m). Defaults to "indoor".
    Returns detections sorted by danger priority with smoothed distances, spatial direction,
    danger tier, tracking ID, cooldown status, and ready-to-speak natural alerts.
    """
    global total_frames_processed, total_processing_time

    image_bytes = await file.read()
    if not image_bytes:
        raise HTTPException(status_code=400, detail="Empty image upload")

    try:
        incoming_detections = json.loads(detections) if detections else []
        if not isinstance(incoming_detections, list):
            raise ValueError("detections must be a JSON list")
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Invalid detections JSON: {exc}")

    def _process():
        start = time.perf_counter()
        frame = decode_phone_image(image_bytes)
        visibility = check_camera_visibility(frame)
        if visibility["is_blocked"] or visibility["is_dark"] or visibility["is_shaky"]:
            elapsed = time.perf_counter() - start
            warn_msg = visibility["warning_message"]
            return [], [warn_msg] if warn_msg else [], warn_msg, visibility, elapsed

        with processing_lock:
            enriched, _ = estimate_distances_for_boxes(frame, incoming_detections)
            analyzed, spoken_alerts, top_alert = scene_tracker.update_and_analyze(enriched, frame.shape[1], environment)
        elapsed = time.perf_counter() - start
        return analyzed, spoken_alerts, top_alert, visibility, elapsed

    try:
        analyzed, spoken_alerts, top_alert, visibility, elapsed = await run_in_threadpool(_process)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    total_frames_processed += 1
    total_processing_time += elapsed

    return JSONResponse({
        "camera_visibility": visibility,
        "latency_ms": round(elapsed * 1000.0, 1),
        "should_vibrate": any(d.get("should_vibrate", False) for d in analyzed),
        "top_alert": top_alert,
        "spoken_alerts": spoken_alerts,
        "detections": analyzed,
    })

print("Depth-Only FastAPI app with Navigation Intelligence is ready! Endpoint: POST /estimate-depth")
