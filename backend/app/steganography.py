"""Steganography Reader & Document Authenticity Verification Module.

Provides:
1. Steganography Reader: Extracts hidden LSB (Least Significant Bit) text embedded inside image pixels.
2. Document Hash Verification: Generates SHA-256 tamper-evident cryptographic hashes for documents.
"""

import hashlib
import struct
import zlib
from pathlib import Path
from typing import Union, Dict, Any, Optional
import cv2
import numpy as np

_STEGO_MAGIC = b"DLS1"
_LEGACY_PREFIXES = ("ED25519_SIG:", "ZK_HMAC")


def compute_document_hash(image_input: Union[str, Path, np.ndarray]) -> str:
    """Computes SHA-256 cryptographic hash of image binary or pixel data."""
    if isinstance(image_input, (str, Path)):
        p = Path(image_input)
        if not p.is_file():
            return ""
        hasher = hashlib.sha256()
        with open(p, "rb") as f:
            while chunk := f.read(65536):
                hasher.update(chunk)
        return hasher.hexdigest()
    elif isinstance(image_input, np.ndarray):
        return hashlib.sha256(image_input.tobytes()).hexdigest()
    return ""


def extract_stego_text(image_input: Union[str, Path, np.ndarray]) -> str:
    """
    Extracts LSB hidden text payload from image pixels.
    Supports:
    1. DLS1 format: magic 'DLS1' + 4-byte BE length + UTF-8 bytes + 4-byte CRC32.
    2. Legacy ASCII fallback ONLY for payloads starting with 'ED25519_SIG:' or 'ZK_HMAC'.
    Returns decoded text or "" if no valid payload is present.
    """
    try:
        if isinstance(image_input, (str, Path)):
            img = cv2.imread(str(image_input))
        else:
            img = image_input

        if img is None or img.size == 0:
            return ""

        flat = img.reshape(-1)
        if flat.size < 64:
            return ""

        # Check 8-byte DLS1 header (4-byte magic + 4-byte length)
        header_bits = (flat[:64] & 1).astype(np.uint8)
        header_bytes = np.packbits(header_bits).tobytes()

        if header_bytes[:4] == _STEGO_MAGIC:
            payload_len = struct.unpack(">I", header_bytes[4:8])[0]
            total_bytes = 8 + payload_len + 4
            total_bits = total_bytes * 8
            if payload_len > 1_000_000 or total_bits > flat.size:
                return ""
            packet_bits = (flat[:total_bits] & 1).astype(np.uint8)
            packet_bytes = np.packbits(packet_bits).tobytes()
            utf8_bytes = packet_bytes[8 : 8 + payload_len]
            stored_crc = struct.unpack(">I", packet_bytes[8 + payload_len : 12 + payload_len])[0]
            if (zlib.crc32(utf8_bytes) & 0xFFFFFFFF) != stored_crc:
                return ""
            return utf8_bytes.decode("utf-8")

        # Legacy fallback: accept ONLY cryptographic signature prefixes
        max_legacy_bits = min(flat.size, 4096)
        legacy_bits = (flat[:max_legacy_bits] & 1).astype(np.uint8)
        legacy_bytes = np.packbits(legacy_bits).tobytes()
        null_idx = legacy_bytes.find(b"\x00")
        raw_slice = legacy_bytes[:null_idx] if null_idx != -1 else legacy_bytes
        try:
            decoded_legacy = raw_slice.decode("ascii").strip()
        except UnicodeDecodeError:
            return ""
        if decoded_legacy.startswith(_LEGACY_PREFIXES):
            return decoded_legacy
        return ""
    except Exception:
        return ""


def embed_stego_text(
    image_input: Union[str, Path, np.ndarray],
    text: str,
    output_path: Optional[Union[str, Path]] = None,
) -> np.ndarray:
    """
    Embeds hidden UTF-8 text payload into image pixel LSBs using DLS1 format:
    magic 'DLS1' + 4-byte BE length + UTF-8 bytes + 4-byte CRC32.
    Always saves output as lossless PNG and warns if input is JPEG.
    """
    if isinstance(image_input, (str, Path)):
        in_path = Path(image_input)
        if in_path.suffix.lower() in (".jpg", ".jpeg"):
            print(f"[Steganography Warning] Input '{in_path.name}' is JPEG; LSB data does not survive JPEG compression. Output will be saved as PNG.")
        img = cv2.imread(str(in_path))
    else:
        img = image_input.copy()

    if img is None:
        raise ValueError("Invalid image input for steganography embedding")

    utf8_bytes = text.encode("utf-8")
    crc = zlib.crc32(utf8_bytes) & 0xFFFFFFFF
    packet = _STEGO_MAGIC + struct.pack(">I", len(utf8_bytes)) + utf8_bytes + struct.pack(">I", crc)
    bits = np.unpackbits(np.frombuffer(packet, dtype=np.uint8))

    flat = img.reshape(-1).copy()
    if flat.size < bits.size:
        raise ValueError(f"Image has {flat.size} channels, but payload requires {bits.size} bits")

    flat[: bits.size] = (flat[: bits.size] & 0xFE) | bits
    stego_img = flat.reshape(img.shape)

    if output_path:
        p = Path(output_path)
        if p.suffix.lower() != ".png":
            print(f"[Steganography Warning] Changing output extension from '{p.suffix}' to '.png' to preserve LSB bits.")
            p = p.with_suffix(".png")
        p.parent.mkdir(parents=True, exist_ok=True)
        cv2.imwrite(str(p), stego_img)
    return stego_img


def verify_document_authenticity(image_path: str, expected_hash: str) -> Dict[str, Any]:
    """Verifies image hash against stored canonical hash to detect tampering."""
    current_hash = compute_document_hash(image_path)
    is_authentic = bool(current_hash and expected_hash and current_hash.lower() == expected_hash.lower())
    return {
        "is_authentic": is_authentic,
        "current_sha256": current_hash,
        "expected_sha256": expected_hash,
        "status": "AUTHENTIC" if is_authentic else "MODIFIED_OR_UNKNOWN"
    }
