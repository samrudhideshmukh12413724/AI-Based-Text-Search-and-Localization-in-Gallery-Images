"""Modular cross-image relationship linking engine for document gallery (Phase 4 Step 6A).

Discovers explainable semantic relationships between distinct document images
that share reliable, high-confidence identifiers (Aadhaar, PAN, Application IDs,
Enrollment IDs, Transaction IDs, Roll Numbers, personal emails, and phone numbers).

Strict Safeguards:
- Complete isolation from duplicate detection (duplicate variants are NEVER cross-linked).
- Zero ML / classification models (purely deterministic and explainable).
- Strict rejection of weak/common words, generic dates, and public helplines.
- Non-destructive: does not delete, merge, or modify images or duplicate canonical mappings.
"""

import json
import re
from typing import Any, Dict, List, Optional, Set, Tuple

from app import database

from datetime import datetime

# Generic / shared email prefixes to reject
GENERIC_EMAIL_PREFIXES: Set[str] = {
    "info@", "support@", "admin@", "contact@", "help@", "noreply@", "service@",
    "mail@", "office@", "webmaster@", "sales@", "billing@",
}

# Generic helplines and invalid phone prefixes
INVALID_PHONE_PREFIXES: Tuple[str, ...] = (
    "1800", "1947", "112", "100", "101", "108",
)

# -----------------------------------------------------------------------------
# Algorithmic Checksum Validation Engines (Verhoeff & Luhn)
# -----------------------------------------------------------------------------
_VERHOEFF_D = [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9],
    [1, 2, 3, 4, 0, 6, 7, 8, 9, 5],
    [2, 3, 4, 0, 1, 7, 8, 9, 5, 6],
    [3, 4, 0, 1, 2, 8, 9, 5, 6, 7],
    [4, 0, 1, 2, 3, 9, 5, 6, 7, 8],
    [5, 9, 8, 7, 6, 0, 4, 3, 2, 1],
    [6, 5, 9, 8, 7, 1, 0, 4, 3, 2],
    [7, 6, 5, 9, 8, 2, 1, 0, 4, 3],
    [8, 7, 6, 5, 9, 3, 2, 1, 0, 4],
    [9, 8, 7, 6, 5, 4, 3, 2, 1, 0],
]

_VERHOEFF_P = [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9],
    [1, 5, 7, 6, 2, 8, 3, 0, 9, 4],
    [5, 8, 0, 3, 7, 9, 6, 1, 4, 2],
    [8, 9, 1, 6, 0, 4, 3, 5, 2, 7],
    [9, 4, 5, 3, 1, 2, 6, 8, 7, 0],
    [4, 2, 8, 6, 5, 7, 3, 9, 0, 1],
    [2, 7, 9, 3, 8, 0, 6, 4, 1, 5],
    [7, 0, 4, 6, 9, 1, 3, 2, 5, 8],
]


def validate_verhoeff(number_str: str, require_12_digits: bool = False) -> bool:
    """Validates UIDAI Aadhaar or general number checksum using Verhoeff algorithm on dihedral group D5."""
    digits = [int(c) for c in number_str if c.isdigit()]
    if not digits:
        return False
    if require_12_digits and len(digits) != 12:
        return False
    c = 0
    for i, item in enumerate(reversed(digits)):
        c = _VERHOEFF_D[c][_VERHOEFF_P[i % 8][item]]
    return c == 0


def validate_luhn(number_str: str) -> bool:
    """Validates card or payment identifiers via the Luhn mod-10 formula."""
    digits = [int(c) for c in number_str if c.isdigit()]
    if len(digits) < 2:
        return False
    checksum = 0
    for i, d in enumerate(reversed(digits)):
        if i % 2 == 1:
            doubled = d * 2
            checksum += doubled - 9 if doubled > 9 else doubled
        else:
            checksum += d
    return checksum % 10 == 0


def validate_pan(pan_str: str) -> bool:
    """Validates Indian Income Tax Permanent Account Number (PAN) structure."""
    clean = pan_str.strip().upper()
    if len(clean) != 10:
        return False
    # 4th char must denote taxpayer category (Person, Company, HUF, Firm, Trust, etc.)
    return bool(re.match(r"^[A-Z]{3}[PCHFATBLJG][A-Z]\d{4}[A-Z]$", clean))


def is_calendar_year(val: str) -> bool:
    """Dynamically determines if a 4-digit token represents a standalone calendar year."""
    if val.isdigit() and len(val) == 4:
        y = int(val)
        current_year = datetime.now().year
        return 1900 <= y <= (current_year + 10)
    return False


def is_valid_identifier_token(val: str) -> bool:
    """
    Algorithmic identifier validation replacing static keyword blacklists.
    Rejects pure English words, repeating digits, and calendar years.
    """
    chars_to_strip = '.,;:"\'#*- \t\n'
    clean = val.strip(chars_to_strip)
    if len(clean) < 3 or len(clean) > 40:
        return False
    # Valid tracking IDs have numbers (Roll No, Application ID, Invoice Ref, Challan)
    if not re.search(r"\d", clean):
        return False
    # Dynamic calendar year exclusion (invariance to 2020-2030 bounds)
    if is_calendar_year(clean):
        return False
    # Digit repetition check (e.g. 00000000, 111111)
    digits_only = re.sub(r"\D", "", clean)
    if len(digits_only) >= 4 and len(set(digits_only)) == 1:
        return False
    return True


def are_duplicates(img_a: Dict[str, Any], img_b: Dict[str, Any]) -> bool:
    """
    Determines if two image records are duplicates of each other,
    or belong to the same duplicate cluster / canonical image.

    Ensures that cross-image linking NEVER links duplicate variants together.
    """
    id_a = img_a.get("id")
    id_b = img_b.get("id")
    if id_a is None or id_b is None or id_a == id_b:
        return True

    canon_a = (
        img_a.get("canonical_image_id")
        if img_a.get("is_duplicate") and img_a.get("canonical_image_id")
        else id_a
    )
    canon_b = (
        img_b.get("canonical_image_id")
        if img_b.get("is_duplicate") and img_b.get("canonical_image_id")
        else id_b
    )

    if canon_a == canon_b:
        return True

    # Check direct canonical pointer
    if img_a.get("canonical_image_id") == id_b or img_b.get("canonical_image_id") == id_a:
        return True

    return False


def extract_strong_identifiers(entities: Dict[str, Any]) -> List[Dict[str, Any]]:
    """
    Extracts validated, high-confidence identifiers from an entities dictionary.
    Excludes weak tokens, common words, generic dates, and public helplines.

    Returns a list of structured identifier records:
    [
        {
            "rel_type": "shared_application_id",
            "value": "ALT-2026-SCH-9042",
            "confidence": 1.0,
            "label": "Application ID"
        },
        ...
    ]
    """
    if not isinstance(entities, dict):
        return []

    strong_ids: List[Dict[str, Any]] = []
    seen_keys: Set[Tuple[str, str]] = set()

    # 1. Aadhaar Numbers (UIDAI 12-digit format)
    for aadhaar in entities.get("aadhaar_numbers", []):
        if not isinstance(aadhaar, str):
            continue
        cleaned = aadhaar.strip()
        digits = re.sub(r"\D", "", cleaned)
        if len(digits) == 12 and len(set(digits)) > 1:
            norm_val = f"{digits[0:4]} {digits[4:8]} {digits[8:12]}"
            key = ("shared_aadhaar", norm_val)
            if key not in seen_keys:
                seen_keys.add(key)
                strong_ids.append({
                    "rel_type": "shared_aadhaar",
                    "value": norm_val,
                    "confidence": 1.0,
                    "label": "Aadhaar Number",
                })

    # 2. PAN Card Numbers (Indian Income Tax 10-char format)
    for pan in entities.get("pan_numbers", []):
        if not isinstance(pan, str):
            continue
        norm_val = pan.strip().upper()
        if len(norm_val) == 10:
            key = ("shared_pan", norm_val)
            if key not in seen_keys:
                seen_keys.add(key)
                strong_ids.append({
                    "rel_type": "shared_pan",
                    "value": norm_val,
                    "confidence": 1.0,
                    "label": "PAN Card",
                })

    # 3. Direct Email Addresses (Excluding generic system addresses)
    for email in entities.get("emails", []):
        if not isinstance(email, str):
            continue
        norm_val = email.strip().lower()
        if any(norm_val.startswith(p) for p in GENERIC_EMAIL_PREFIXES):
            continue
        if "@" in norm_val and len(norm_val.split("@")[0]) >= 2:
            key = ("shared_email", norm_val)
            if key not in seen_keys:
                seen_keys.add(key)
                strong_ids.append({
                    "rel_type": "shared_email",
                    "value": norm_val,
                    "confidence": 0.95,
                    "label": "Email Address",
                })

    # 4. Personal Mobile / Phone Numbers (Excluding helplines)
    for phone in entities.get("phone_numbers", []):
        if not isinstance(phone, str):
            continue
        digits = re.sub(r"\D", "", phone.strip())
        if len(digits) == 10 and len(set(digits)) > 1:
            if any(digits.startswith(p) for p in INVALID_PHONE_PREFIXES):
                continue
            if digits == "1234567890":
                continue
            key = ("shared_phone", digits)
            if key not in seen_keys:
                seen_keys.add(key)
                strong_ids.append({
                    "rel_type": "shared_phone",
                    "value": digits,
                    "confidence": 0.95,
                    "label": "Phone Number",
                })

    # 5. Structured Administrative & Academic IDs
    for id_item in entities.get("ids", []):
        if not isinstance(id_item, dict):
            continue
        raw_val = str(id_item.get("value", "")).strip(".,;:\"'#*- \t\n")
        raw_type = str(id_item.get("type", "")).strip()

        # Algorithmic validation replacing static blacklists
        if not is_valid_identifier_token(raw_val):
            continue
        val_upper = raw_val.upper()

        # E. Map to specific explainable relationship type
        type_lower = raw_type.lower()
        if "app" in type_lower:
            rel_type = "shared_application_id"
            label = "Application ID"
        elif "enroll" in type_lower:
            rel_type = "shared_enrollment_id"
            label = "Enrollment ID"
        elif "roll" in type_lower or "hall" in type_lower:
            rel_type = "shared_roll_number"
            label = "Roll Number"
        elif "txn" in type_lower or "transaction" in type_lower:
            rel_type = "shared_transaction_id"
            label = "Transaction ID"
        elif "student" in type_lower:
            rel_type = "shared_student_id"
            label = "Student ID"
        elif "reg" in type_lower:
            rel_type = "shared_registration_id"
            label = "Registration ID"
        else:
            rel_type = "shared_id"
            label = f"{raw_type} ID" if raw_type and raw_type != "ID" else "Document ID"

        key = (rel_type, val_upper)
        if key not in seen_keys:
            seen_keys.add(key)
            strong_ids.append({
                "rel_type": rel_type,
                "value": raw_val,
                "confidence": 1.0,
                "label": label,
            })

    return strong_ids


def find_relationships_between_images(
    img_a: Dict[str, Any], img_b: Dict[str, Any]
) -> List[Dict[str, Any]]:
    """
    Discovers any strong cross-image relationships between two documents.
    Enforces duplicate isolation: returns [] if images are duplicates of each other.
    """
    if are_duplicates(img_a, img_b):
        return []

    # Parse entities
    ent_a = img_a.get("entities") or {}
    if not ent_a and img_a.get("entities_json"):
        try:
            ent_a = json.loads(img_a["entities_json"])
        except Exception:
            ent_a = {}

    ent_b = img_b.get("entities") or {}
    if not ent_b and img_b.get("entities_json"):
        try:
            ent_b = json.loads(img_b["entities_json"])
        except Exception:
            ent_b = {}

    ids_a = extract_strong_identifiers(ent_a)
    ids_b = extract_strong_identifiers(ent_b)

    if not ids_a or not ids_b:
        return []

    relationships: List[Dict[str, Any]] = []
    seen_rel = set()

    for item_a in ids_a:
        for item_b in ids_b:
            # Check for value match (case-insensitive for alphanumeric strings, exact for normalized formats)
            val_a = item_a["value"].strip().upper()
            val_b = item_b["value"].strip().upper()

            if val_a == val_b:
                # Prefer the more specific relationship type
                rel_type = item_a["rel_type"]
                label = item_a["label"]
                conf = min(item_a["confidence"], item_b["confidence"])

                rel_key = (rel_type, val_a)
                if rel_key not in seen_rel:
                    seen_rel.add(rel_key)
                    relationships.append({
                        "source_image_id": img_a["id"],
                        "target_image_id": img_b["id"],
                        "relationship_type": rel_type,
                        "confidence_score": conf,
                        "evidence": item_a["value"],
                        "reason": f"Both documents share {label}: '{item_a['value']}'",
                    })

    return relationships


def link_corpus(persist: bool = True, canonical_only: bool = True, user_id: Optional[int] = None) -> List[Dict[str, Any]]:
    """
    Scans the gallery corpus in SQLite, discovers valid cross-image relationships
    between distinct non-duplicate documents belonging to the SAME user, and optionally persists them into the
    `image_relationships` table.
    """
    all_images = database.list_images(user_id=user_id)
    if canonical_only:
        images = [img for img in all_images if not img.get("is_duplicate")]
    else:
        images = all_images

    if not images or len(images) < 2:
        return []

    discovered_relationships: List[Dict[str, Any]] = []

    # If persisting and user_id is None, clear existing table first for a clean state
    if persist and user_id is None:
        database.clear_all_relationships()

    num_images = len(images)
    for i in range(num_images):
        for j in range(i + 1, num_images):
            img_a = images[i]
            img_b = images[j]

            # Strict tenant isolation check: NEVER link across different user accounts
            if img_a.get("user_id") != img_b.get("user_id"):
                continue

            # Fast skip if duplicates
            if are_duplicates(img_a, img_b):
                continue

            rels = find_relationships_between_images(img_a, img_b)
            for rel in rels:
                discovered_relationships.append(rel)
                if persist:
                    database.save_relationship(
                        source_image_id=rel["source_image_id"],
                        target_image_id=rel["target_image_id"],
                        relationship_type=rel["relationship_type"],
                        confidence_score=rel["confidence_score"],
                        evidence=rel["evidence"],
                        bidirectional=True,
                    )

    return discovered_relationships


def link_image(image_id: int, persist: bool = True) -> List[Dict[str, Any]]:
    """
    Discovers relationships for a single image against all other non-duplicate
    images belonging to the SAME user in SQLite.
    """
    target_image = database.get_image_by_id(image_id)
    if not target_image:
        return []

    # If target is duplicate variant, resolve to canonical
    if target_image.get("is_duplicate") and target_image.get("canonical_image_id"):
        target_image = database.get_image_by_id(target_image["canonical_image_id"])
        if not target_image:
            return []

    user_id = target_image.get("user_id")
    canonical_images = [
        img for img in database.list_images(user_id=user_id) 
        if not img.get("is_duplicate") and img.get("id") != target_image["id"]
    ]
    discovered: List[Dict[str, Any]] = []

    for other_image in canonical_images:
        if other_image["id"] == target_image["id"]:
            continue
        if are_duplicates(target_image, other_image):
            continue

        rels = find_relationships_between_images(target_image, other_image)
        for rel in rels:
            discovered.append(rel)
            if persist:
                database.save_relationship(
                    source_image_id=rel["source_image_id"],
                    target_image_id=rel["target_image_id"],
                    relationship_type=rel["relationship_type"],
                    confidence_score=rel["confidence_score"],
                    evidence=rel["evidence"],
                    bidirectional=True,
                )

    return discovered


def get_image_relationships(image_id: int, user_id: Optional[int] = None) -> List[Dict[str, Any]]:
    """
    Retrieves all stored cross-image relationships for an image from SQLite,
    enriched with human-readable reason and target image metadata.
    Enforces strict tenant isolation: only returns relationships to images owned by the user.
    """
    img = database.get_image_by_id(image_id, user_id=user_id)
    if not img:
        return []

    lookup_id = image_id
    if img.get("is_duplicate") and img.get("canonical_image_id"):
        lookup_id = img["canonical_image_id"]

    target_user_id = user_id if user_id is not None else img.get("user_id")
    raw_relationships = database.get_related_images(lookup_id)
    formatted = []
    for r in raw_relationships:
        item = dict(r)
        target_doc = database.get_image_by_id(item["target_image_id"])
        if not target_doc:
            continue
        if target_user_id is not None and target_doc.get("user_id") != target_user_id:
            continue

        rel_type = item.get("relationship_type", "")
        evidence = item.get("evidence", "")
        type_clean = rel_type.replace("shared_", "").replace("_", " ").title()
        item["reason"] = f"Shares {type_clean}: '{evidence}'"
        formatted.append(item)
    return formatted
