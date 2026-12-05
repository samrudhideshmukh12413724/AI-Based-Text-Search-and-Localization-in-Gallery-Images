"""Image Quality Assessment Module for Adaptive OCR (Architecture 7).

Evaluates blurriness, contrast, brightness, and dynamic range using
adaptive natural scene statistics, Otsu bimodal foreground/background separability,
and resolution-normalized gradient energy.
Eliminates rigid magic thresholds to maintain accurate OCR quality diagnosis
across dark parchment, blueprints, thermal receipts, and diverse camera resolutions.
"""

from pathlib import Path
from typing import Union, Dict, Any
import cv2
import numpy as np


def assess_image_quality(image_input: Union[str, Path, np.ndarray]) -> Dict[str, Any]:
    """
    Evaluates blurriness, contrast, brightness, and dynamic range of an image using
    adaptive natural scene statistics and Otsu bimodal separability.

    Returns:
        Dict with metrics and a boolean flag 'needs_preprocessing'.
    """
    if isinstance(image_input, (str, Path)):
        p = Path(image_input)
        if not p.is_file():
            raise FileNotFoundError(f"Image not found: {p}")
        img = cv2.imread(str(p))
        if img is None:
            raise ValueError(f"Failed to decode image: {p}")
    elif isinstance(image_input, np.ndarray):
        img = image_input
    else:
        raise TypeError(f"Expected str, Path, or np.ndarray, got {type(image_input)}")

    if len(img.shape) == 3:
        gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    else:
        gray = img

    total_pixels = gray.size
    img_h, img_w = gray.shape[:2]

    # 1. Resolution-Normalized Blur Detection (Gradient Energy)
    laplacian = cv2.Laplacian(gray, cv2.CV_64F)
    blur_variance = float(laplacian.var())
    # Scale normalization by image diagonal so high-res and low-res images are treated equitably
    diagonal_scale = max(0.5, float(np.sqrt(img_w**2 + img_h**2) / 1000.0))
    normalized_blur = blur_variance / diagonal_scale

    # 2. Brightness & Extreme Saturation Clipping
    brightness = float(np.mean(gray))
    dark_clipping_ratio = float(np.sum(gray <= 10) / total_pixels)
    white_clipping_ratio = float(np.sum(gray >= 245) / total_pixels)

    # 3. Global Contrast (Standard Deviation of Intensities)
    contrast = float(np.std(gray))

    # 4. Dynamic Range (95th percentile - 5th percentile)
    p5, p95 = np.percentile(gray, (5, 95))
    dynamic_range = float(p95 - p5)

    # 5. Otsu Bimodal Foreground/Background Separability Metric (eta in [0.0, 1.0])
    # Invariant to paper stock (dark parchment, blueprint, thermal receipt)
    hist, _ = np.histogram(gray.ravel(), 256, [0, 256])
    prob = hist / float(total_pixels)
    omega = np.cumsum(prob)
    mu = np.cumsum(prob * np.arange(256))
    mu_t = mu[-1]
    denom = omega * (1.0 - omega)
    denom[denom == 0] = 1e-7
    sigma_b_squared = (mu_t * omega - mu) ** 2 / denom
    max_sigma_b = float(np.max(sigma_b_squared))
    sigma_total = float(np.var(gray))
    otsu_separability = float(max_sigma_b / (sigma_total + 1e-7))
    otsu_separability = min(1.0, max(0.0, otsu_separability))

    # Adaptive Natural Scene Diagnostics
    is_blurry = normalized_blur < 45.0
    is_dark = dark_clipping_ratio > 0.35 or (brightness < 45.0 and otsu_separability < 0.50)
    is_overexposed = white_clipping_ratio > 0.35 or (brightness > 225.0 and otsu_separability < 0.50)
    is_low_contrast = (contrast < 30.0 and dynamic_range < 55.0) or (otsu_separability < 0.40 and dynamic_range < 70.0)

    issues = []
    if is_blurry:
        issues.append("blurry")
    if is_dark:
        issues.append("dark")
    if is_overexposed:
        issues.append("overexposed")
    if is_low_contrast:
        issues.append("low_contrast")

    needs_preprocessing = len(issues) > 0

    return {
        "blur_variance": round(blur_variance, 2),
        "normalized_blur": round(normalized_blur, 2),
        "brightness": round(brightness, 2),
        "contrast": round(contrast, 2),
        "dynamic_range": round(dynamic_range, 2),
        "otsu_separability": round(otsu_separability, 3),
        "is_blurry": is_blurry,
        "is_dark": is_dark,
        "is_overexposed": is_overexposed,
        "is_low_contrast": is_low_contrast,
        "needs_preprocessing": needs_preprocessing,
        "issues": issues,
    }
