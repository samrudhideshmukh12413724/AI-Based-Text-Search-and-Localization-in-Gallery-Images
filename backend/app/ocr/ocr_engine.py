"""Adaptive Dual-Pass OCR Engine.

Executes quality-aware, confidence-weighted OCR using EasyOCR.
Compares baseline vs adaptively preprocessed images to maximize
word confidence and character completeness while preserving
word-level bounding boxes and diagnostic metadata.
"""

from pathlib import Path
from typing import Union, List, Dict, Any, Optional
import os
import time
import cv2
import easyocr
import numpy as np
import torch

from app.ocr.quality import assess_image_quality
from app.ocr.preprocessing import (
    preprocess_for_ocr,
    detect_and_deskew_multi_oriented,
    restore_broken_strokes_ring_growing,
)


from PIL import Image, ImageOps

_readers: Dict[tuple, easyocr.Reader] = {}
_loaded_ocr_languages: List[str] = []


def get_loaded_ocr_languages() -> List[str]:
    """Returns the languages loaded by the active EasyOCR reader."""
    return list(_loaded_ocr_languages)


def get_ocr_reader(languages: Optional[List[str]] = None) -> easyocr.Reader:
    """Singleton getter for EasyOCR Reader with multi-language caching (English, Hindi, Marathi)."""
    global _readers, _loaded_ocr_languages
    target_langs = tuple(sorted(languages)) if languages else ("en", "hi", "mr")
    if target_langs not in _readers:
        download_enabled = os.getenv("DOCULENS_OFFLINE_DEMO") != "1"
        try:
            _readers[target_langs] = easyocr.Reader(
                list(target_langs),
                gpu=False,
                verbose=False,
                download_enabled=download_enabled,
            )
            _loaded_ocr_languages = list(target_langs)
            print(f"[OCR Engine] Loaded OCR reader languages: {_loaded_ocr_languages}")
        except Exception as exc:
            print(
                f"[OCR Engine] Reader initialization for {','.join(target_langs)} "
                f"failed ({type(exc).__name__}: {exc}); falling back to English/Marathi."
            )
            try:
                _readers[target_langs] = easyocr.Reader(
                    ["en", "mr"],
                    gpu=False,
                    verbose=False,
                    download_enabled=download_enabled,
                )
                _loaded_ocr_languages = ["en", "mr"]
                print(f"[OCR Engine] Loaded fallback OCR reader languages: {_loaded_ocr_languages}")
            except Exception as fallback_exc:
                print(
                    f"[OCR Engine] English/Marathi reader initialization failed "
                    f"({type(fallback_exc).__name__}: {fallback_exc}); falling back to English only."
                )
                _readers[target_langs] = easyocr.Reader(
                    ["en"],
                    gpu=False,
                    verbose=False,
                    download_enabled=download_enabled,
                )
                _loaded_ocr_languages = ["en"]
                print(f"[OCR Engine] Loaded fallback OCR reader languages: {_loaded_ocr_languages}")
    return _readers[target_langs]


def _load_image(image_input: Union[str, Path, np.ndarray]) -> np.ndarray:
    """Loads image from path or returns copy of numpy array with EXIF orientation correction."""
    if isinstance(image_input, (str, Path)):
        p = Path(image_input)
        if not p.is_file():
            raise FileNotFoundError(f"Image not found: {p}")
        try:
            pil_img = Image.open(p)
            pil_img = ImageOps.exif_transpose(pil_img)
            img = cv2.cvtColor(np.array(pil_img.convert("RGB")), cv2.COLOR_RGB2BGR)
        except Exception:
            img = cv2.imread(str(p))
        if img is None:
            raise ValueError(f"Failed to read image: {p}")
        return img
    elif isinstance(image_input, np.ndarray):
        return image_input.copy()
    else:
        raise TypeError(f"Unsupported image type: {type(image_input)}")


DEVANAGARI_DIGITS_MAP = str.maketrans("०१२३४५६७८९", "0123456789")


def _parse_easyocr_results(raw_results: list) -> tuple[str, float, list[dict]]:
    """
    Parses EasyOCR (bbox, text, conf) output tuples.
    Normalizes Devanagari digits to standard digits for consistent search.
    Returns (multiline_text, mean_confidence, word_boxes).
    """
    lines = []
    word_boxes = []
    conf_scores = []

    for item in raw_results:
        if len(item) < 3:
            continue
        poly_pts, text_val, conf = item
        raw_text = str(text_val).strip()
        if not raw_text:
            continue

        # Normalize Devanagari numerals (०-९ -> 0-9)
        clean_text = raw_text.translate(DEVANAGARI_DIGITS_MAP)

        lines.append(clean_text)
        conf_scores.append(float(conf))

        # Convert polygon points [[x1,y1],[x2,y2],[x3,y3],[x4,y4]] to bounding box [x, y, w, h]
        try:
            pts = np.array(poly_pts, dtype=np.int32)
            x, y, w, h = cv2.boundingRect(pts)
            word_boxes.append({
                "text": clean_text,
                "confidence": round(float(conf), 3),
                "bbox": {"x": int(x), "y": int(y), "width": int(w), "height": int(h)}
            })
        except Exception:
            word_boxes.append({
                "text": clean_text,
                "confidence": round(float(conf), 3),
                "bbox": {}
            })

    full_text = "\n".join(lines)
    mean_conf = float(np.mean(conf_scores)) if conf_scores else 0.0
    return full_text, mean_conf, word_boxes


def _score_transcription(text: str, mean_conf: float) -> float:
    """
    Quality heuristic scoring a transcription candidate.
    Balances recognition confidence with completeness (character count).
    """
    alnum_chars = sum(1 for c in text if c.isalnum())
    if alnum_chars == 0 or mean_conf <= 0:
        return 0.0
    return mean_conf * float(np.log1p(alnum_chars))


def _has_text_regions(gray_img: np.ndarray) -> bool:
    """Fast (<20ms) OpenCV stroke/edge pre-check to skip OCR on blank or non-text photos."""
    try:
        if gray_img is None or gray_img.size == 0:
            return False
        h, w = gray_img.shape[:2]
        max_side = max(h, w)
        if max_side > 640:
            sc = 640.0 / float(max_side)
            small = cv2.resize(gray_img, (max(1, int(w * sc)), max(1, int(h * sc))), interpolation=cv2.INTER_AREA)
        else:
            small = gray_img
        grad_x = cv2.Sobel(small, cv2.CV_16S, 1, 0, ksize=3)
        abs_gx = cv2.convertScaleAbs(grad_x)
        _, thresh = cv2.threshold(abs_gx, 45, 255, cv2.THRESH_BINARY)
        edge_density = float(np.mean(thresh > 0))
        if edge_density < 0.002:
            return False
        kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (9, 3))
        closed = cv2.morphologyEx(thresh, cv2.MORPH_CLOSE, kernel)
        contours, _ = cv2.findContours(closed, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        text_clusters = 0
        for cnt in contours:
            _, _, cw, ch = cv2.boundingRect(cnt)
            if cw >= 8 and ch >= 5 and (cw * ch) >= 40:
                aspect = cw / float(max(1, ch))
                if 0.2 <= aspect <= 15.0:
                    text_clusters += 1
                    if text_clusters >= 2:
                        return True
        return edge_density >= 0.015
    except Exception:
        return True


def _estimate_orientation_is_rotated_90(gray_img: np.ndarray) -> bool:
    """Lightweight (<15ms) projection-profile check: True if vertical text lines dominate horizontal."""
    try:
        h, w = gray_img.shape[:2]
        if max(h, w) > 640:
            sc = 640.0 / float(max(h, w))
            small = cv2.resize(gray_img, (max(1, int(w * sc)), max(1, int(h * sc))), interpolation=cv2.INTER_AREA)
        else:
            small = gray_img
        edges = cv2.Canny(small, 60, 180)
        horz_var = float(np.var(np.mean(edges, axis=1)))
        vert_var = float(np.var(np.mean(edges, axis=0)))
        return vert_var > (horz_var * 1.35)
    except Exception:
        return False


def _scale_for_ocr(gray_img: np.ndarray, max_dim: int = 1600) -> np.ndarray:
    """Resizes large images so max dimension is 1600px, speeding up CPU OCR by ~3-4x."""
    h, w = gray_img.shape[:2]
    if max(h, w) > max_dim:
        scale = max_dim / float(max(h, w))
        new_w, new_h = int(w * scale), int(h * scale)
        return cv2.resize(gray_img, (new_w, new_h), interpolation=cv2.INTER_AREA)
    return gray_img


def _unrotate_poly(pts: np.ndarray, ori: str, H_sc: int, W_sc: int) -> np.ndarray:
    """Un-rotates polygon points back to the unrotated scaled image coordinate frame."""
    x = pts[:, 0]
    y = pts[:, 1]
    if ori == "0":
        return pts.copy()
    elif ori == "90_cw":
        # in 90 CW: x_rot = H_sc - 1 - y_orig, y_rot = x_orig
        x_unrot = y
        y_unrot = H_sc - 1 - x
        return np.stack([x_unrot, y_unrot], axis=1)
    elif ori == "90_ccw":
        # in 90 CCW: x_rot = y_orig, y_rot = W_sc - 1 - x_orig
        x_unrot = W_sc - 1 - y
        y_unrot = x
        return np.stack([x_unrot, y_unrot], axis=1)
    elif ori == "180":
        x_unrot = W_sc - 1 - x
        y_unrot = H_sc - 1 - y
        return np.stack([x_unrot, y_unrot], axis=1)
    elif ori.startswith("affine_"):
        # Paper 3 Multi-Oriented Arbitrary Angle Inverse Affine Projection
        try:
            ang = float(ori.split("_")[1])
            center = (W_sc // 2, H_sc // 2)
            M_inv = cv2.getRotationMatrix2D(center, -ang, 1.0)
            pts_homo = np.hstack([pts, np.ones((pts.shape[0], 1), dtype=np.float32)])
            unrot = (M_inv @ pts_homo.T).T
            return unrot
        except Exception:
            return pts.copy()
    return pts.copy()



def _box_iou(b1: dict, b2: dict) -> float:
    """Computes Intersection over Union between two axis-aligned bounding boxes."""
    x1, y1, w1, h1 = b1["x"], b1["y"], b1["width"], b1["height"]
    x2, y2, w2, h2 = b2["x"], b2["y"], b2["width"], b2["height"]
    xi1 = max(x1, x2)
    yi1 = max(y1, y2)
    xi2 = min(x1 + w1, x2 + w2)
    yi2 = min(y1 + h1, y2 + h2)
    inter_w = max(0, xi2 - xi1)
    inter_h = max(0, yi2 - yi1)
    inter_area = inter_w * inter_h
    if inter_area == 0:
        return 0.0
    union_area = (w1 * h1) + (w2 * h2) - inter_area
    return inter_area / float(union_area) if union_area > 0 else 0.0


def extract_text_adaptive(
    image_input: Union[str, Path, np.ndarray],
    languages: Optional[List[str]] = None
) -> Dict[str, Any]:
    """
    High-level Multi-Orientation Adaptive OCR Orchestrator.

    Workflow:
    1. Assesses image quality (blur, contrast, brightness).
    2. Scales large images to 1600px max dimension for fast processing.
    3. Runs OCR across 0° (native) and 90° CW (fanned passes, tickets, landscape phone shots).
    4. Automatically evaluates 90° CCW and 180° if initial passes detect sparse text.
    5. Un-rotates all polygon bounding boxes back to the original full-size image canvas.
    6. Selectively deduplicates overlapping detections without dropping different nearby words.
    7. Supports multilingual Marathi/Devanagari text extraction.
    8. Preserves word-level bounding boxes and confidence for in-image yellow highlighting.
    """
    from difflib import SequenceMatcher
    from app.translation import is_devanagari

    t_ocr_start = time.perf_counter()
    img = _load_image(image_input)
    H_orig, W_orig = img.shape[:2]

    # Step 1: Scale down huge camera photos for fast CPU processing (preserves aspect ratio)
    max_dim = int(os.getenv("OCR_MAX_DIM", "1024"))
    scale = float(max_dim) / max(H_orig, W_orig) if max(H_orig, W_orig) > max_dim else 1.0
    if scale < 1.0:
        scaled = cv2.resize(img, (int(W_orig * scale), int(H_orig * scale)), interpolation=cv2.INTER_AREA)
    else:
        scaled = img.copy()
    H_sc, W_sc = scaled.shape[:2]

    # Assess quality for diagnostic metadata
    if len(scaled.shape) == 3:
        scaled_gray = cv2.cvtColor(scaled, cv2.COLOR_BGR2GRAY)
    else:
        scaled_gray = scaled.copy()
    quality_report = assess_image_quality(scaled_gray)

    # Step 1A: Fast (<20ms) OpenCV text-region pre-check
    if os.getenv("OCR_TEXT_PRECHECK", "1").strip().lower() not in ("0", "false", "no", "off"):
        if not _has_text_regions(scaled_gray):
            t_pre_total = time.perf_counter() - t_ocr_start
            print(f"[Timing][OCR] total={t_pre_total:.3f}s (skipped non-text image via precheck)")
            return {
                "text": "",
                "confidence": 0.0,
                "word_boxes": [],
                "image_width": W_orig,
                "image_height": H_orig,
                "quality": quality_report,
                "preprocessing_applied": ["text_precheck_skipped_non_text"],
                "pass_selected": "precheck_skip",
                "scores": {"total_boxes": 0, "mean_confidence": 0.0},
            }

    # Step 1B: Document 4-point Perspective Dewarping & Magic Color Shadow Removal
    preprocessing_applied = []
    inv_homography = None
    try:
        from app.ocr.document_enhancer import enhance_document_pipeline
        enhanced_scaled, enhance_meta = enhance_document_pipeline(scaled)
        if enhance_meta.get("perspective_dewarped"):
            preprocessing_applied.append("perspective_dewarped")
            inv_homography = enhance_meta.get("inv_homography")
        if enhance_meta.get("shadow_removal_applied"):
            preprocessing_applied.append("magic_color_shadow_removed")
        scaled = enhanced_scaled
        H_sc, W_sc = scaled.shape[:2]
    except Exception as e:
        print(f"[OCR Preprocessing] Document enhancer fallback: {e}")

    # Determine languages and reader: Default to trilingual English + Hindi + Marathi (Devanagari)
    target_langs = list(languages) if languages else ["en", "hi", "mr"]
    use_mr = "mr" in target_langs or "hi" in target_langs
    reader = get_ocr_reader(target_langs)

    all_raw_boxes = []

    is_low_contrast = quality_report.get("is_low_contrast", False)

    def _project_poly_to_orig_bbox(pts: np.ndarray, ori_tag: str) -> dict:
        unrot_pts = _unrotate_poly(pts, ori_tag, H_sc, W_sc)
        if inv_homography is not None and not ori_tag.endswith("_mr"):
            unrot_pts = cv2.perspectiveTransform(
                unrot_pts.reshape(-1, 1, 2).astype(np.float32),
                inv_homography.astype(np.float64),
            ).reshape(-1, 2)
        orig_pts = unrot_pts / scale
        x, y, w, h = cv2.boundingRect(orig_pts.astype(np.int32))
        x = max(0, min(W_orig - 1, x))
        y = max(0, min(H_orig - 1, y))
        w = max(1, min(W_orig - x, w))
        h = max(1, min(H_orig - y, h))
        return {"x": int(x), "y": int(y), "width": int(w), "height": int(h)}

    def _extract_boxes_for_image(img_canvas, ori_tag):
        boxes = []
        try:
            with torch.inference_mode():
                raw_res = reader.readtext(
                    img_canvas,
                    text_threshold=0.22,
                    low_text=0.12,
                    link_threshold=0.20,
                    slope_ths=0.40,
                    contrast_ths=0.04,
                    adjust_contrast=0.4 if is_low_contrast else 0.0,
                    width_ths=0.70,
                    batch_size=4,
                )
            for item in raw_res:
                if len(item) < 3:
                    continue
                poly_pts, text_val, conf = item
                clean_text = str(text_val).strip().translate(DEVANAGARI_DIGITS_MAP)
                if not clean_text or float(conf) < 0.12:
                    continue
                # Only suppress single isolated diacritic noise
                if len(clean_text) <= 1 and is_devanagari(clean_text) and float(conf) < 0.30:
                    continue
                pts = np.array(poly_pts, dtype=np.float32)
                boxes.append({
                    "text": clean_text,
                    "confidence": round(float(conf), 3),
                    "bbox": _project_poly_to_orig_bbox(pts, ori_tag),
                    "orientation": ori_tag,
                })
        except Exception as e:
            print(f"[OCR Engine] Error on orientation {ori_tag}: {e}")
        return boxes

    def _calc_orientation_score(boxes: list[dict]) -> float:
        alnum_count = sum(len([c for c in b["text"] if c.isalnum()]) for b in boxes)
        valid_words = sum(len(b["text"].split()) for b in boxes if len(b["text"].strip()) >= 2)
        conf_sum = sum(b.get("confidence", 0.0) for b in boxes if len(b["text"].strip()) >= 2)
        return (conf_sum * 1.0) + (alnum_count * 0.5) + (valid_words * 1.0)

    # 1. Native 0° Pass
    t0 = time.perf_counter()
    boxes_0 = _extract_boxes_for_image(scaled, "0")
    t_pass0 = time.perf_counter() - t0
    score_0 = _calc_orientation_score(boxes_0)
    valid_words_0 = [b["text"] for b in boxes_0 if len(b["text"]) >= 2 and any(c.isalnum() for c in b["text"])]

    t_orient = 0.0
    # 2. Fast Orientation Decision:
    # If 0° detected at least 4 valid words with strong alphanumeric density (score >= 12.0),
    # the document is already upright (e.g. PAN card, ID, receipt, invoice).
    # Accept 0° immediately for a 4x-10x ingestion speedup.
    # Only evaluate alternative rotations if 0° detected sparse/unconfident text.
    fast_ocr_mode = os.getenv("OCR_FAST_MODE", "0").strip().lower() in ("1", "true", "yes", "on")
    if (len(valid_words_0) >= 5) or (len(valid_words_0) >= 4 and score_0 >= 12.0) or (fast_ocr_mode and (len(valid_words_0) >= 2 or len(boxes_0) == 0)):
        all_raw_boxes = boxes_0
        preprocessing_applied.append("orientation_0_confident")
    else:
        t_ori_start = time.perf_counter()
        preprocessing_applied.append("multi_orientation_evaluation")
        best_ori_name = "0"
        best_ori_score = score_0 * 1.25 + 1.5  # Proportionate native upright bias
        best_boxes = boxes_0

        is_rot_90 = _estimate_orientation_is_rotated_90(scaled_gray)
        if is_rot_90:
            alt_orientations = [
                ("90_cw", cv2.rotate(scaled, cv2.ROTATE_90_CLOCKWISE)),
                ("90_ccw", cv2.rotate(scaled, cv2.ROTATE_90_COUNTERCLOCKWISE)),
            ]
        elif len(boxes_0) == 0 and not fast_ocr_mode:
            alt_orientations = [
                ("180", cv2.rotate(scaled, cv2.ROTATE_180)),
            ]
        else:
            alt_orientations = []
        for ori_name, ori_img in alt_orientations:
            cur_boxes = _extract_boxes_for_image(ori_img, ori_name)
            cur_score = _calc_orientation_score(cur_boxes)
            if cur_score > best_ori_score:
                best_ori_score = cur_score
                best_ori_name = ori_name
                best_boxes = cur_boxes
                # Early break: If this alternative orientation detected strong confident text (>= 5 words and score >= 20.0),
                # stop rotation search immediately rather than evaluating remaining orientations
                if cur_score >= 20.0 and len([b for b in cur_boxes if len(b["text"].strip()) >= 2]) >= 5:
                    break

        all_raw_boxes = best_boxes
        preprocessing_applied.append(f"orientation_{best_ori_name}_selected")

        # 2B. Paper 3 (Shivakumara et al.) Multi-Oriented Arbitrary Tilt Rectification (+/- 45°)
        # When orthogonal passes detect sparse/tilted text, detect the dominant baseline slant
        if len([b for b in all_raw_boxes if len(b["text"].strip()) >= 2]) < 5 or best_ori_score < 15.0:
            deskewed_canvas, detected_slant = detect_and_deskew_multi_oriented(scaled_gray, max_angle=45.0)
            if abs(detected_slant) >= 2.5:
                slant_tag = f"affine_{detected_slant}"
                # Convert grayscale deskewed canvas to 3-channel for OCR reader
                slant_img = cv2.cvtColor(deskewed_canvas, cv2.COLOR_GRAY2BGR)
                slant_boxes = _extract_boxes_for_image(slant_img, slant_tag)
                slant_score = _calc_orientation_score(slant_boxes)
                if slant_score > best_ori_score:
                    best_ori_score = slant_score
                    all_raw_boxes = slant_boxes
                    preprocessing_applied.append(f"paper3_multi_oriented_deskew_{detected_slant}deg")

        # 2C. Paper 3 (Shivakumara et al.) Minimum Cost Path Ring Growing Stroke Restoration
        # If words remain sparse or faint, reinforce broken character strokes along contours
        if len([b for b in all_raw_boxes if len(b["text"].strip()) >= 2]) < 3:
            restored_canvas = restore_broken_strokes_ring_growing(scaled_gray)
            restored_img = cv2.cvtColor(restored_canvas, cv2.COLOR_GRAY2BGR)
            restored_boxes = _extract_boxes_for_image(restored_img, "0")
            restored_score = _calc_orientation_score(restored_boxes)
            if restored_score > best_ori_score:
                all_raw_boxes = restored_boxes
                preprocessing_applied.append("paper3_ring_growing_stroke_restoration")
        t_orient = time.perf_counter() - t_ori_start


    # Multilingual Marathi Handling:
    # NEVER run Marathi OCR on English documents simply because word count is low!
    # Marathi scan should ONLY execute if:
    # 1. The user explicitly passed languages=['mr'] or ['en', 'mr']
    # 2. OR at least 3 genuine multi-character Devanagari words were detected in the winning pass
    devanagari_boxes = [b for b in all_raw_boxes if is_devanagari(b["text"]) and len(b["text"].strip()) >= 3]
    should_run_marathi = use_mr or len(devanagari_boxes) >= 3

    t_marathi = 0.0
    if should_run_marathi and not use_mr:
        t_mr_start = time.perf_counter()
        try:
            reader_mr = get_ocr_reader(["en", "mr"])
            with torch.inference_mode():
                raw_res_mr = reader_mr.readtext(
                    scaled,
                    text_threshold=0.45,
                    low_text=0.25,
                    link_threshold=0.30,
                    slope_ths=0.35,
                )
            for item in raw_res_mr:
                if len(item) < 3:
                    continue
                poly_pts, text_val, conf = item
                clean_text = str(text_val).strip().translate(DEVANAGARI_DIGITS_MAP)
                if not clean_text or float(conf) < 0.25:
                    continue
                if is_devanagari(clean_text) and len(clean_text) >= 3:
                    pts = np.array(poly_pts, dtype=np.float32)
                    all_raw_boxes.append({
                        "text": clean_text,
                        "confidence": round(float(conf), 3),
                        "bbox": _project_poly_to_orig_bbox(pts, "0"),
                        "orientation": "0_mr"
                    })
            preprocessing_applied.append("marathi_scan")
        except Exception as mr_err:
            print(f"[OCR Engine] Marathi scan note: {mr_err}")
        t_marathi = time.perf_counter() - t_mr_start

    # Devanagari-only refinement pass: for Devanagari documents only, run ["hi", "mr"]
    # and keep its Devanagari boxes only if average confidence is higher.
    if devanagari_boxes or (should_run_marathi and len(devanagari_boxes) >= 1):
        try:
            t_dev_start = time.perf_counter()
            reader_dev = get_ocr_reader(["hi", "mr"])
            with torch.inference_mode():
                raw_dev = reader_dev.readtext(
                    scaled,
                    text_threshold=0.35,
                    low_text=0.20,
                    link_threshold=0.30,
                    slope_ths=0.35,
                )
            dev_new_boxes = []
            for item in raw_dev:
                if len(item) < 3:
                    continue
                poly_pts, text_val, conf = item
                clean_text = str(text_val).strip().translate(DEVANAGARI_DIGITS_MAP)
                if not clean_text or float(conf) < 0.20:
                    continue
                if is_devanagari(clean_text):
                    pts = np.array(poly_pts, dtype=np.float32)
                    dev_new_boxes.append({
                        "text": clean_text,
                        "confidence": round(float(conf), 3),
                        "bbox": _project_poly_to_orig_bbox(pts, "0"),
                        "orientation": "0_dev",
                    })
            if dev_new_boxes:
                old_dev_conf = float(np.mean([float(b.get("confidence", 0.0)) for b in devanagari_boxes])) if devanagari_boxes else 0.0
                new_dev_conf = float(np.mean([float(b.get("confidence", 0.0)) for b in dev_new_boxes]))
                if new_dev_conf > old_dev_conf:
                    all_raw_boxes = [b for b in all_raw_boxes if not is_devanagari(b.get("text", ""))] + dev_new_boxes
                    preprocessing_applied.append("devanagari_hi_mr_pass")
            t_marathi += time.perf_counter() - t_dev_start
        except Exception as dev_err:
            print(f"[OCR Engine] Devanagari ['hi','mr'] pass note: {dev_err}")

    # 4. Handwriting & Signature Recognition Pass:
    # If the document has sparse printed text (< 12 words) or contains handwriting / signatures,
    # apply stroke-preserving ink enhancement and handwriting-profile OCR.
    t_hw = 0.0
    valid_words = [b["text"] for b in all_raw_boxes if len(b["text"]) >= 2 and any(c.isalnum() for c in b["text"])]
    if not fast_ocr_mode and (len(valid_words) < 3 or (quality_report.get("is_low_contrast") and len(valid_words) < 5)):
        t_hw_start = time.perf_counter()
        try:
            from app.ocr.handwriting import enhance_handwritten_ink, read_handwriting_with_easyocr
            hw_canvas = enhance_handwritten_ink(scaled)
            hw_boxes = read_handwriting_with_easyocr(
                reader,
                hw_canvas,
                scale=1.0,
                devanagari_digits_map=DEVANAGARI_DIGITS_MAP,
            )
            if hw_boxes:
                for hb in hw_boxes:
                    bx = hb.get("bbox") or {}
                    hx, hy, hw, hh = bx.get("x", 0), bx.get("y", 0), bx.get("width", 0), bx.get("height", 0)
                    if hw > 0 and hh > 0:
                        poly = np.array(
                            [[hx, hy], [hx + hw, hy], [hx + hw, hy + hh], [hx, hy + hh]],
                            dtype=np.float32,
                        )
                        hb["bbox"] = _project_poly_to_orig_bbox(poly, "0")
                all_raw_boxes.extend(hw_boxes)
                preprocessing_applied.append("handwriting_ink_enhancement")
        except Exception as hw_err:
            print(f"[OCR Engine] Handwriting pass note: {hw_err}")
        t_hw = time.perf_counter() - t_hw_start

    # Deduplicate overlapping boxes: only drop if bounding boxes overlap AND text is same/similar
    all_raw_boxes.sort(key=lambda b: -b["confidence"])
    merged_boxes = []
    for b in all_raw_boxes:
        is_dupe = False
        for mb in merged_boxes:
            iou = _box_iou(b["bbox"], mb["bbox"])
            if iou > 0.40:
                t1, t2 = b["text"].lower(), mb["text"].lower()
                if t1 == t2 or SequenceMatcher(None, t1, t2).ratio() > 0.65:
                    is_dupe = True
                    break
        if not is_dupe:
            merged_boxes.append(b)

    # Post-processing script consistency filter:
    # Only remove isolated 1-character Devanagari noise/diacritics if confidence is low,
    # while strictly preserving genuine 2+ character Marathi words (e.g. पुणे, नाव, बस, फी)
    merged_boxes = [b for b in merged_boxes if not (is_devanagari(b["text"]) and len(b["text"].strip()) <= 1 and float(b.get("confidence", 1.0)) < 0.35)]

    # Sort merged boxes by reading order: top-to-bottom, left-to-right
    merged_boxes.sort(key=lambda b: (b["bbox"]["y"] // 40, b["bbox"]["x"]))

    # 5. Optional TrOCR Handwriting Line Refinement (additive, guarded by ENABLE_TROCR)
    enable_trocr = os.getenv("ENABLE_TROCR", "true").strip().lower() not in ("0", "false", "no", "off")
    if enable_trocr and merged_boxes:
        try:
            avg_conf = float(np.mean([float(b.get("confidence", 0.0)) for b in merged_boxes]))
            valid_hw_words = [
                b for b in merged_boxes
                if len(b.get("text", "").strip()) >= 2 and any(c.isalnum() for c in b.get("text", ""))
            ]
            short_or_garbled = sum(
                1 for b in merged_boxes
                if sum(1 for c in b.get("text", "") if c.isalnum()) <= 2
                or float(b.get("confidence", 0.0)) < 0.45
            )
            is_handwritten = (
                not devanagari_boxes
                and (
                    avg_conf < 0.5
                    or len(valid_hw_words) < 8
                    or short_or_garbled > (len(merged_boxes) * 0.5)
                )
            )
            if is_handwritten:
                from app.ocr.handwriting import get_trocr_recognizer

                recognizer = get_trocr_recognizer()
                if recognizer.ensure_loaded():
                    # Group word boxes into horizontal lines by vertical center
                    ordered = sorted(
                        [b for b in merged_boxes if (b.get("bbox") or {}).get("width", 0) > 0 and (b.get("bbox") or {}).get("height", 0) > 0],
                        key=lambda b: (b["bbox"]["y"] + b["bbox"]["height"] / 2.0, b["bbox"]["x"]),
                    )
                    lines: list[list[dict]] = []
                    for box in ordered:
                        bx = box["bbox"]
                        cy = bx["y"] + bx["height"] / 2.0
                        placed = False
                        for line in lines:
                            ref_bx = line[0]["bbox"]
                            ref_cy = ref_bx["y"] + ref_bx["height"] / 2.0
                            tol = max(18.0, 0.6 * ref_bx["height"])
                            if abs(cy - ref_cy) <= tol:
                                line.append(box)
                                placed = True
                                break
                        if not placed:
                            lines.append([box])

                    refined_boxes: list[dict] = []
                    trocr_improved = False
                    pad = 8
                    for line_idx, line in enumerate(lines):
                        line_sorted = sorted(line, key=lambda b: b["bbox"]["x"])
                        if line_idx >= 25:
                            refined_boxes.extend(line_sorted)
                            continue

                        x1 = max(0, min(b["bbox"]["x"] for b in line_sorted) - pad)
                        y1 = max(0, min(b["bbox"]["y"] for b in line_sorted) - pad)
                        x2 = min(W_orig, max(b["bbox"]["x"] + b["bbox"]["width"] for b in line_sorted) + pad)
                        y2 = min(H_orig, max(b["bbox"]["y"] + b["bbox"]["height"] for b in line_sorted) + pad)

                        crop = img[y1:y2, x1:x2] if (x2 > x1 and y2 > y1) else None
                        trocr_text = recognizer.recognize_crop(crop) if crop is not None else None
                        easy_line_text = " ".join(b.get("text", "") for b in line_sorted).strip()

                        trocr_alnum = sum(1 for c in (trocr_text or "") if c.isalnum())
                        easy_alnum = sum(1 for c in easy_line_text if c.isalnum())

                        if trocr_text and trocr_alnum > easy_alnum:
                            ux1 = min(b["bbox"]["x"] for b in line_sorted)
                            uy1 = min(b["bbox"]["y"] for b in line_sorted)
                            ux2 = max(b["bbox"]["x"] + b["bbox"]["width"] for b in line_sorted)
                            uy2 = max(b["bbox"]["y"] + b["bbox"]["height"] for b in line_sorted)
                            refined_boxes.append({
                                "text": trocr_text,
                                "confidence": round(max(float(line_sorted[0].get("confidence", 0.5)), 0.75), 3),
                                "bbox": {
                                    "x": int(ux1),
                                    "y": int(uy1),
                                    "width": int(max(1, ux2 - ux1)),
                                    "height": int(max(1, uy2 - uy1)),
                                },
                                "orientation": line_sorted[0].get("orientation", "0"),
                            })
                            trocr_improved = True
                        else:
                            refined_boxes.extend(line_sorted)

                    if refined_boxes:
                        merged_boxes = refined_boxes
                        if trocr_improved:
                            preprocessing_applied.append("trocr_handwriting_refinement")

            # 5B. Signature-Zone TrOCR Crop (for legible cursive signature names)
            joined_lower = " ".join(b.get("text", "").lower() for b in merged_boxes)
            has_sig_cue = any(
                kw in joined_lower
                for kw in ("signature", "signatory", "signed", "sincerely", "faithfully", "sd/-")
            )
            if (has_sig_cue or len(merged_boxes) <= 2) and not devanagari_boxes and H_orig >= 60 and W_orig >= 60:
                from app.ocr.handwriting import get_trocr_recognizer

                recognizer = get_trocr_recognizer()
                if recognizer.ensure_loaded():
                    sx1, sy1 = int(W_orig * 0.56), int(H_orig * 0.68)
                    sx2, sy2 = int(W_orig * 0.96), int(H_orig * 0.93)
                    sig_crop = img[sy1:sy2, sx1:sx2]
                    if sig_crop is not None and sig_crop.size > 0:
                        sig_gray = cv2.cvtColor(sig_crop, cv2.COLOR_BGR2GRAY) if len(sig_crop.shape) == 3 else sig_crop
                        dark_ratio = float(np.mean(sig_gray < 180))
                        if 0.005 <= dark_ratio <= 0.45:
                            sig_text = recognizer.recognize_crop(sig_crop)
                            if sig_text:
                                letters = sum(1 for c in sig_text if c.isalpha())
                                if (
                                    3 <= len(sig_text) <= 45
                                    and letters >= max(3, int(len(sig_text) * 0.70))
                                    and sig_text.lower() not in joined_lower
                                ):
                                    merged_boxes.append({
                                        "text": sig_text,
                                        "confidence": 0.65,
                                        "bbox": {
                                            "x": sx1,
                                            "y": sy1,
                                            "width": max(1, sx2 - sx1),
                                            "height": max(1, sy2 - sy1),
                                        },
                                        "orientation": "0",
                                        "is_signature_name": True,
                                    })
                                    preprocessing_applied.append("trocr_signature_zone")
        except Exception as trocr_err:
            print(f"[OCR Engine] TrOCR refinement skipped: {trocr_err}")

    # Construct clean multiline text
    text_lines = [b["text"] for b in merged_boxes]
    full_text = "\n".join(text_lines)
    mean_conf = float(np.mean([b["confidence"] for b in merged_boxes])) if merged_boxes else 0.0

    t_ocr_total = time.perf_counter() - t_ocr_start
    print(
        f"[Timing][OCR] total={t_ocr_total:.2f}s pass0={t_pass0:.2f}s "
        f"orient={t_orient:.2f}s marathi={t_marathi:.2f}s hw={t_hw:.2f}s"
    )

    return {
        "text": full_text,
        "confidence": round(mean_conf, 3),
        "word_boxes": merged_boxes,
        "image_width": W_orig,
        "image_height": H_orig,
        "quality": quality_report,
        "preprocessing_applied": preprocessing_applied,
        "pass_selected": "multi_orientation_fusion",
        "scores": {
            "total_boxes": len(merged_boxes),
            "mean_confidence": round(mean_conf, 3),
        }
    }


def extract_text(
    image_input: Union[str, Path, np.ndarray],
    languages: Optional[List[str]] = None
) -> str:
    """
    Drop-in backward compatible wrapper returning multiline text string.
    """
    res = extract_text_adaptive(image_input, languages=languages)
    return res["text"]

