"""PATENTABLE INNOVATION 2 (2026): Real-Time Spatial Forgery Field Localization Engine.

Combines JPEG Error Level Analysis (ELA) variance maps with OCR word bounding boxes
to pinpoint specific forged, photoshopped, or digitally manipulated text fields.
Features inter-text-box baseline normalization to eliminate false-positive forgery alarms
on standard high-contrast printed text contours.
"""

import io
from pathlib import Path
from typing import Union, Dict, Any, List
import cv2
import numpy as np
from PIL import Image, ImageChops


def localize_forged_text_fields(
    image_input: Union[str, Path, np.ndarray],
    word_boxes: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """
    Overlays ELA pixel variance onto OCR word bounding boxes using inter-text baseline
    statistics to locate specific forged or spliced text fields.
    """
    try:
        if isinstance(image_input, (str, Path)):
            p = Path(image_input)
            if not p.is_file():
                return {"is_analyzed": False, "forged_fields": []}
            orig_img = Image.open(p).convert("RGB")
        elif isinstance(image_input, np.ndarray):
            rgb_arr = cv2.cvtColor(image_input, cv2.COLOR_BGR2RGB)
            orig_img = Image.fromarray(rgb_arr)
        else:
            return {"is_analyzed": False, "forged_fields": []}

        # 1. Compute JPEG Error Level Analysis (ELA) difference map at Q=90
        buf = io.BytesIO()
        orig_img.save(buf, format="JPEG", quality=90)
        buf.seek(0)
        resaved_img = Image.open(buf)

        ela_img = ImageChops.difference(orig_img, resaved_img)
        ela_np = np.array(ela_img)
        gray_ela = cv2.cvtColor(ela_np, cv2.COLOR_RGB2GRAY)

        img_h, img_w = gray_ela.shape[:2]
        global_mean = float(np.mean(gray_ela))
        global_std = float(np.std(gray_ela))

        # 2. Extract ELA statistics across all valid text bounding boxes
        rois_data = []
        for box in word_boxes:
            bbox = box.get("bbox", {})
            x = int(bbox.get("x", 0))
            y = int(bbox.get("y", 0))
            w = int(bbox.get("width", 0))
            h = int(bbox.get("height", 0))

            if w > 0 and h > 0 and x >= 0 and y >= 0 and (x + w) <= img_w and (y + h) <= img_h:
                roi = gray_ela[y:y+h, x:x+w]
                if roi.size > 0:
                    roi_mean = float(np.mean(roi))
                    roi_max = float(np.max(roi))
                    rois_data.append((box, roi_mean, roi_max))

        # 3. Compute Inter-Text-Box Baseline
        # Text contours naturally have higher compression noise than blank margins.
        # Spliced/forged text is detected relative to other text boxes in the same document.
        if len(rois_data) >= 3:
            all_text_means = [r[1] for r in rois_data]
            text_baseline_mean = float(np.mean(all_text_means))
            text_baseline_std = max(float(np.std(all_text_means)), 3.0)
            threshold_mean = text_baseline_mean + 2.5 * text_baseline_std
            min_max_cutoff = 195.0
        else:
            text_baseline_mean = global_mean
            text_baseline_std = global_std
            threshold_mean = global_mean + 2.5 * global_std
            min_max_cutoff = 185.0

        forged_fields: List[Dict[str, Any]] = []

        for box, roi_mean, roi_max in rois_data:
            text = box.get("text", "")
            bbox = box.get("bbox", {})

            # Forgery anomaly: error level substantially exceeds inter-text baseline
            if roi_mean > threshold_mean and roi_max > min_max_cutoff:
                suspicion_level = "HIGH" if roi_max > 220.0 else "MEDIUM"
                forged_fields.append({
                    "text": text,
                    "bbox": bbox,
                    "local_error_mean": round(roi_mean, 2),
                    "local_error_max": round(roi_max, 2),
                    "suspicion_level": suspicion_level,
                    "reason": f"Inter-text compression anomaly ({roi_mean:.1f} vs text baseline {text_baseline_mean:.1f})",
                })

        return {
            "is_analyzed": True,
            "total_words_inspected": len(word_boxes),
            "text_baseline_mean": round(text_baseline_mean, 2),
            "text_baseline_std": round(text_baseline_std, 2),
            "forged_fields_detected_count": len(forged_fields),
            "forged_fields": forged_fields,
            "status": "FORGERY_SUSPECTS_FOUND" if forged_fields else "NO_FORGERY_DETECTED",
        }
    except Exception as e:
        return {"is_analyzed": False, "error": str(e), "forged_fields": []}
