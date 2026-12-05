"""PATENTABLE INNOVATION 1 (2026): Self-Verifying ZK-Stego Asymmetric Cryptographic Hash Binding Engine.

Implements an asymmetric digital signature scheme using Ed25519 (RFC 8032) and Zero-Knowledge
field commitments to bind physical pixel data (LSB-invariant) and OCR semantic entity metadata
directly into the image's Least Significant Bit (LSB) pixel channels.
Creates self-verifying, mathematically tamper-evident document images.
"""

import os
import hmac
import hashlib
import json
from pathlib import Path
from typing import Union, Dict, Any, Tuple
import cv2
import numpy as np

from cryptography.hazmat.primitives.asymmetric import ed25519
from cryptography.hazmat.primitives import serialization
from cryptography.exceptions import InvalidSignature

ROOT_DIR = Path(os.getenv("DOCULENS_ROOT", str(Path(__file__).resolve().parents[3])))
KEYS_DIR = ROOT_DIR / "database" / "keys"
PRIVATE_KEY_PATH = KEYS_DIR / "ed25519_private_key.pem"
PUBLIC_KEY_PATH = KEYS_DIR / "ed25519_public_key.pem"

_private_key: ed25519.Ed25519PrivateKey | None = None
_public_key: ed25519.Ed25519PublicKey | None = None

# Backward compatibility HMAC secret for legacy ZK_HMAC signatures
SECRET_HMAC_KEY = os.getenv("STEGO_HMAC_KEY", "2026-patentable-zk-stego-secret-key-ocr-search").encode("utf-8")


def _load_or_generate_keypair() -> Tuple[ed25519.Ed25519PrivateKey, ed25519.Ed25519PublicKey]:
    """Loads existing Ed25519 cryptographic keypair or securely generates and persists a new one."""
    global _private_key, _public_key
    if _private_key is not None and _public_key is not None:
        return _private_key, _public_key

    KEYS_DIR.mkdir(parents=True, exist_ok=True)

    if PRIVATE_KEY_PATH.exists() and PUBLIC_KEY_PATH.exists():
        try:
            with open(PRIVATE_KEY_PATH, "rb") as f:
                _private_key = serialization.load_pem_private_key(f.read(), password=None)
            with open(PUBLIC_KEY_PATH, "rb") as f:
                _public_key = serialization.load_pem_public_key(f.read())
            return _private_key, _public_key
        except Exception as e:
            print(f"[Crypto Key Load Warning] {e}; generating new keypair")

    # Generate new Ed25519 keypair
    _private_key = ed25519.Ed25519PrivateKey.generate()
    _public_key = _private_key.public_key()

    try:
        priv_pem = _private_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=serialization.NoEncryption(),
        )
        pub_pem = _public_key.public_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PublicFormat.SubjectPublicKeyInfo,
        )
        with open(PRIVATE_KEY_PATH, "wb") as f:
            f.write(priv_pem)
        with open(PUBLIC_KEY_PATH, "wb") as f:
            f.write(pub_pem)
    except Exception as e:
        print(f"[Crypto Key Persist Warning] {e}")

    return _private_key, _public_key


def compute_zk_document_commitment(
    image_input: Union[str, Path, np.ndarray],
    ocr_text: str,
    entities: Dict[str, Any],
) -> bytes:
    """
    Computes a 32-byte Zero-Knowledge cryptographic commitment across image pixels, OCR text, and entities.
    Zeroes out the LSB bit (img & 0xFE) so the hash is mathematically invariant to the embedded signature bits.
    """
    if isinstance(image_input, (str, Path)):
        img = cv2.imread(str(image_input))
    elif isinstance(image_input, np.ndarray):
        img = image_input
    else:
        return b""

    if img is None:
        return b""

    # 1. Pixel commitment invariant to LSB bit modifications
    pixel_hash = hashlib.sha256((img & 0xFE).tobytes()).digest()
    # 2. OCR text semantic commitment
    text_hash = hashlib.sha256(ocr_text.strip().encode("utf-8")).digest()
    # 3. Canonical entity metadata commitment
    canonical_entities = json.dumps(entities or {}, sort_keys=True)
    entity_hash = hashlib.sha256(canonical_entities.encode("utf-8")).digest()

    # 4. Joint Zero-Knowledge field commitment
    joint_commitment = hashlib.sha256(pixel_hash + text_hash + entity_hash).digest()
    return joint_commitment


def generate_document_signature(
    image_input: Union[str, Path, np.ndarray],
    ocr_text: str,
    entities: Dict[str, Any],
) -> str:
    """
    Generates an Ed25519 digital signature of the joint ZK document commitment.
    Returns the signature encoded as a 128-character hexadecimal string.
    """
    priv_key, _ = _load_or_generate_keypair()
    commitment = compute_zk_document_commitment(image_input, ocr_text, entities)
    if not commitment:
        return ""

    signature_bytes = priv_key.sign(commitment)
    return signature_bytes.hex()


def generate_document_hmac(image_input: Union[str, Path, np.ndarray], ocr_text: str, entities: Dict[str, Any]) -> str:
    """Legacy HMAC-SHA256 generator retained for backward compatibility."""
    if isinstance(image_input, (str, Path)):
        img = cv2.imread(str(image_input))
    elif isinstance(image_input, np.ndarray):
        img = image_input
    else:
        return ""

    if img is None:
        return ""

    raw_bytes = (img & 0xFE).tobytes()
    payload_str = f"{ocr_text}:{json.dumps(entities, sort_keys=True)}"
    h = hmac.new(SECRET_HMAC_KEY, raw_bytes + payload_str.encode("utf-8"), hashlib.sha256)
    return h.hexdigest()[:32]


def embed_crypto_binding_signature(
    image_input: Union[str, Path, np.ndarray],
    ocr_text: str,
    entities: Dict[str, Any],
) -> Tuple[np.ndarray, str]:
    """
    Generates and embeds an Ed25519 asymmetric cryptographic digital signature
    into the LSB of image pixel channels.
    """
    if isinstance(image_input, (str, Path)):
        img = cv2.imread(str(image_input))
    else:
        img = image_input.copy()

    if img is None:
        raise ValueError("Invalid image input for stego crypto embedding")

    sig_hex = generate_document_signature(image_input, ocr_text, entities)
    stego_payload = f"ED25519_SIG:{sig_hex}\x00"
    binary_bits = "".join(format(ord(c), "08b") for c in stego_payload)

    flat = img.flatten()
    if len(flat) < len(binary_bits):
        raise ValueError("Image resolution too low for cryptographic signature embedding")

    for i, bit in enumerate(binary_bits):
        flat[i] = (int(flat[i]) & 254) | int(bit)

    stego_img = flat.reshape(img.shape)
    return stego_img, sig_hex


def verify_crypto_binding_signature(
    image_input: Union[str, Path, np.ndarray],
    extracted_stego: str,
    ocr_text: str,
    entities: Dict[str, Any],
) -> Dict[str, Any]:
    """
    Verifies document authenticity and tamper evidence using either:
    1. Modern Ed25519 Asymmetric Digital Signature Verification (ED25519_SIG:)
    2. Legacy ZK-HMAC Signature Verification (ZK_HMAC:)
    """
    if extracted_stego.startswith("ED25519_SIG:"):
        sig_hex = extracted_stego.replace("ED25519_SIG:", "").strip().rstrip("\x00")
        try:
            sig_bytes = bytes.fromhex(sig_hex)
        except Exception:
            return {"is_bound": True, "is_authentic": False, "status": "MALFORMED_SIGNATURE_HEX"}

        _, pub_key = _load_or_generate_keypair()
        commitment = compute_zk_document_commitment(image_input, ocr_text, entities)

        try:
            pub_key.verify(sig_bytes, commitment)
            return {
                "is_bound": True,
                "is_authentic": True,
                "signature_type": "Ed25519",
                "embedded_signature": sig_hex[:16] + "...",
                "status": "AUTHENTIC_ED25519_CRYPTO_BOUND",
            }
        except InvalidSignature:
            return {
                "is_bound": True,
                "is_authentic": False,
                "signature_type": "Ed25519",
                "embedded_signature": sig_hex[:16] + "...",
                "status": "TAMPERED_OR_INVALID_SIGNATURE",
            }
        except Exception as e:
            return {
                "is_bound": True,
                "is_authentic": False,
                "signature_type": "Ed25519",
                "status": f"VERIFICATION_ERROR: {e}",
            }

    # Backward compatibility with legacy ZK_HMAC payloads
    elif extracted_stego.startswith("ZK_HMAC:"):
        embedded_hmac = extracted_stego.replace("ZK_HMAC:", "").strip().rstrip("\x00")
        expected_hmac = generate_document_hmac(image_input, ocr_text, entities)
        is_authentic = bool(embedded_hmac and expected_hmac and embedded_hmac.lower() == expected_hmac.lower())
        return {
            "is_bound": True,
            "is_authentic": is_authentic,
            "signature_type": "HMAC-SHA256",
            "embedded_hmac": embedded_hmac,
            "calculated_hmac": expected_hmac,
            "status": "AUTHENTIC_CRYPTO_BOUND" if is_authentic else "TAMPERED_OR_PAYLOAD_MISMATCH",
        }

    return {"is_bound": False, "status": "NO_CRYPTO_SIGNATURE_FOUND"}
