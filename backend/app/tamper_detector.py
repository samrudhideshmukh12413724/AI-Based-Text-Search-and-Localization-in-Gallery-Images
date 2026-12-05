"""Document Tampering & Photo Edit Detection Module (Error Level Analysis - ELA).

Performs Error Level Analysis (ELA) to detect digital manipulation, photoshopped text,
cloned pixels, or spliced regions in uploaded document images.
"""

import io
from pathlib import Path
from typing import Union, Dict, Any
import cv2
import numpy as np
from PIL import Image, ImageChops, ImageEnhance


def analyze_document_tampering(image_input: Union[str, Path, np.ndarray], quality: int = 90) -> Dict[str, Any]:
    """
    Performs JPEG Error Level Analysis (ELA) to detect photoshopped or edited image areas.
    
    1. Saves image in-memory at a fixed JPEG compression quality (default 90%).
    2. Computes pixel-by-pixel absolute difference (Error Level) between original and resaved image.
    3. Scales the error difference to produce an ELA heatmap.
    4. Computes a tamper suspicion score based on local error variance spikes.
    """
    try:
        # Load image into PIL Image format
        if isinstance(image_input, (str, Path)):
            p = Path(image_input)
            if not p.is_file():
                return {"is_analyzed": False, "tamper_score": 0.0, "status": "FILE_NOT_FOUND"}
            orig_img = Image.open(p).convert("RGB")
        elif isinstance(image_input, np.ndarray):
            rgb_arr = cv2.cvtColor(image_input, cv2.COLOR_BGR2RGB)
            orig_img = Image.fromarray(rgb_arr)
        else:
            return {"is_analyzed": False, "tamper_score": 0.0, "status": "INVALID_INPUT"}

        # 1. Save at target JPEG quality in memory
        buffer = io.BytesIO()
        orig_img.save(buffer, format="JPEG", quality=quality)
        buffer.seek(0)
        resaved_img = Image.open(buffer)

        # 2. Compute absolute difference (ELA)
        ela_img = ImageChops.difference(orig_img, resaved_img)

        # 3. Calculate UNSCALED raw error metrics directly from pixel residuals.
        # Do NOT apply global (255 / max_diff) brightness stretching before scoring,
        # because localized high-contrast edits raise max_diff and compress background
        # std_error downward, inverting tamper scores (forged scoring lower than clean).
        ela_raw = np.asarray(ela_img, dtype=np.float32)
        mean_error = float(np.mean(ela_raw))
        std_error = float(np.std(ela_raw))
        max_error = float(np.max(ela_raw))

        # Spatial 16x16 block hotspot analysis on per-pixel channel maximums
        per_px = np.max(ela_raw, axis=2)
        h, w = per_px.shape
        if h >= 16 and w >= 16:
            bh, bw = h // 16, w // 16
            blocks = per_px[: bh * 16, : bw * 16].reshape(bh, 16, bw, 16).mean(axis=(1, 3))
        else:
            blocks = per_px
        p50_block = float(np.percentile(blocks, 50))
        p75_block = float(np.percentile(blocks, 75))
        p99_block = float(np.percentile(blocks, 99))
        max_block = float(np.max(blocks))

        top2pct_excess = max(0.0, p99_block - p50_block)
        hotspot_excess = max(0.0, max_block - p75_block)

        # Monotonic heuristic score on raw ELA residuals + spatial block hotspot contrast
        raw_score = (
            0.10 * std_error
            + 0.045 * top2pct_excess
            + 0.03 * hotspot_excess
            + 0.004 * max_error
        )
        tamper_score = min(1.0, round(float(raw_score), 3))
        is_suspicious = tamper_score >= 0.55

        return {
            "is_analyzed": True,
            "tamper_score": tamper_score,
            "is_suspicious": is_suspicious,
            "status": "SUSPICIOUS_EDITS_DETECTED" if is_suspicious else "ORIGINAL_UNALTERED",
            "mean_error": round(mean_error, 2),
            "std_error": round(std_error, 2),
            "max_error": round(max_error, 2),
            "localized_hotspot_excess": round(hotspot_excess, 2),
            "top2pct_block_excess": round(top2pct_excess, 2),
            "disclaimer": (
                "Single-image ELA is a non-conclusive heuristic sensitive to double "
                "JPEG recompression, high-frequency natural textures, and lossless PNG assets."
            ),
        }
    except Exception as e:
        return {"is_analyzed": False, "tamper_score": 0.0, "status": f"ERROR: {str(e)}"}
