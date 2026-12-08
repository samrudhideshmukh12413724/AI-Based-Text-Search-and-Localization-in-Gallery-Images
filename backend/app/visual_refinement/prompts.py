"""Prompt Ensembling Module for Phase 4 Step 7A: Modular CLIP Open-Vocabulary Search Refinement.

Constructs deterministic, generic prompt templates for arbitrary visual queries without
hardcoding object-specific lists.
"""

from typing import List
import re


_QUERY_TYPO_MAP = {
    "scenary": "scenery",
    "sceneries": "scenery",
    "signaure": "signature",
    "signatre": "signature",
    "bussiness": "business",
    "reciept": "receipt",
    "invocie": "invoice",
    "adhar": "aadhaar",
    "aadhar": "aadhaar",
}


def sanitize_query(query: str) -> str:
    """Deterministically sanitizes, trims, and normalizes user query string."""
    if not query:
        return ""
    # Normalize multiple whitespaces into a single space, strip, and lowercase
    cleaned = re.sub(r"\s+", " ", query.strip()).lower()
    words = [_QUERY_TYPO_MAP.get(word, word) for word in cleaned.split(" ")]
    return " ".join(words)


def build_prompt_ensemble(query: str) -> List[str]:
    """
    Generates a deterministic domain-neutral prompt ensemble for an arbitrary visual query Q.

    Avoids biasing photographic or scene queries toward paper/document textures while preserving
    recognition of visual objects inside documents and photos alike.
    """
    clean_q = sanitize_query(query)
    if not clean_q:
        return []

    return [
        clean_q,
        f"a photo of {clean_q}",
        f"an image of {clean_q}",
        f"a picture showing {clean_q}",
        f"a clear visual depiction of {clean_q}",
    ]
