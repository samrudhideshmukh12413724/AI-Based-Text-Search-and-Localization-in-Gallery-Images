"""PATENTABLE INNOVATION 3 (2026): Shannon Entropy-Weighted Adaptive Multi-Modal Fusion Ranker.

Calculates continuous Shannon entropy H(Q) of search queries to dynamically adjust feature weights
across 6 modalities (OCR, Semantic Embeddings, BLIP Captions, QR Web Metadata, LSB Stego, and ELA Tampering)
via a smooth logistic sigmoidal gating function:
    sigma(H) = 1.0 / (1.0 + exp(-k * (H - H_0)))
eliminating discrete step discontinuities.
"""

import math
from typing import Dict, Any


def compute_shannon_entropy(query: str) -> float:
    """Computes Shannon entropy H(Q) measuring query complexity and character distribution."""
    clean_q = query.strip().lower()
    if not clean_q:
        return 0.0

    length = len(clean_q)
    freq: Dict[str, int] = {}
    for c in clean_q:
        freq[c] = freq.get(c, 0) + 1

    entropy = 0.0
    for c, count in freq.items():
        p = count / length
        entropy -= p * math.log2(p)

    return round(entropy, 3)


class EntropyAdaptiveMultiModalRanker:
    """
    Patentable Ranker: Dynamically adjusts multi-modal weights based on continuous Shannon Query Entropy H(Q).
    Employs logistic sigmoidal gating to smoothly interpolate between exact-lexical retrieval and
    deep multimodal semantic retrieval without cliff-edge transitions.
    """

    def __init__(self, k_slope: float = 1.8, h_inflection: float = 2.8):
        self.k_slope = k_slope
        self.h_inflection = h_inflection

    def compute_adaptive_weights(self, query: str) -> Dict[str, float]:
        """
        Dynamically adjusts 6 modality weights based on query entropy H(Q) via continuous sigmoid gating.
        sigma(H) close to 0 -> Low-entropy queries (short keywords/IDs) prioritize OCR & Exact QR.
        sigma(H) close to 1 -> High-entropy queries (complex phrases/sentences) prioritize Semantic & BLIP.
        """
        entropy = compute_shannon_entropy(query)

        # Continuous logistic sigmoidal gating factor
        # Bounds exponent to avoid numerical overflow
        z = max(-15.0, min(15.0, self.k_slope * (entropy - self.h_inflection)))
        sigma_h = 1.0 / (1.0 + math.exp(-z))

        # Smooth continuous interpolation between keyword mode (sigma=0) and semantic mode (sigma=1)
        raw_ocr = 0.45 - (0.20 * sigma_h)
        raw_semantic = 0.20 + (0.15 * sigma_h)
        raw_blip = 0.10 + (0.15 * sigma_h)
        raw_qr = 0.15 - (0.05 * sigma_h)
        raw_stego = 0.05 - (0.02 * sigma_h)
        raw_tamper_pen = 0.05 - (0.03 * sigma_h)

        # Strict simplex normalization: sum of 5 retrieval channel weights = 1.000
        total_sum = raw_ocr + raw_semantic + raw_blip + raw_qr + raw_stego
        w_ocr = raw_ocr / total_sum
        w_semantic = raw_semantic / total_sum
        w_blip = raw_blip / total_sum
        w_qr = raw_qr / total_sum
        w_stego = raw_stego / total_sum

        return {
            "shannon_entropy": entropy,
            "sigmoidal_gate": round(sigma_h, 4),
            "w_ocr": round(w_ocr, 4),
            "w_semantic": round(w_semantic, 4),
            "w_blip": round(w_blip, 4),
            "w_qr": round(w_qr, 4),
            "w_stego": round(w_stego, 4),
            "w_tamper_pen": round(raw_tamper_pen, 4),
        }

    def compute_entropy_fused_score(
        self,
        query: str,
        s_ocr: float,
        s_semantic: float,
        s_blip: float,
        s_qr: float,
        s_stego: float,
        tamper_score: float,
    ) -> float:
        """
        Computes final entropy-fused relevance score with continuous tamper noise penalization.
        """
        w = self.compute_adaptive_weights(query)

        raw_score = (
            w["w_ocr"] * s_ocr
            + w["w_semantic"] * s_semantic
            + w["w_blip"] * s_blip
            + w["w_qr"] * s_qr
            + w["w_stego"] * s_stego
        )

        # Dynamic Tamper Noise Penalization
        tamper_penalty = w["w_tamper_pen"] * max(0.0, tamper_score - 0.50)
        final_score = max(0.0, min(1.0, raw_score - tamper_penalty))

        return round(final_score, 4)
