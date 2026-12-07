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
_COMMON_DELIMITERS = (
    b"#####",
    b"====",
    b"<<END>>",
    b"[END]",
    b"$t3g0",
    b"###",
    b"$$$",
    b"~~~",
    b"|||",
    b"<END>",
)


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


def _extract_from_flat_stream(flat: np.ndarray) -> str:
    """Attempts DLS1, length-prefixed, crypto prefix, and delimited ASCII extraction on a 1D uint8 channel stream (MSB-first & LSB-first)."""
    if flat.size < 64:
        return ""

    for bitorder in ("big", "little"):
        # 1. Check 8-byte DLS1 header (4-byte magic + 4-byte length)
        header_bits = (flat[:64] & 1).astype(np.uint8)
        header_bytes = np.packbits(header_bits, bitorder=bitorder).tobytes()

        if header_bytes[:4] == _STEGO_MAGIC:
            payload_len = struct.unpack(">I", header_bytes[4:8])[0]
            total_bytes = 8 + payload_len + 4
            total_bits = total_bytes * 8
            if 0 <= payload_len <= 1_000_000 and total_bits <= flat.size:
                packet_bits = (flat[:total_bits] & 1).astype(np.uint8)
                packet_bytes = np.packbits(packet_bits, bitorder=bitorder).tobytes()
                utf8_bytes = packet_bytes[8 : 8 + payload_len]
                stored_crc = struct.unpack(">I", packet_bytes[8 + payload_len : 12 + payload_len])[0]
                if (zlib.crc32(utf8_bytes) & 0xFFFFFFFF) == stored_crc:
                    return utf8_bytes.decode("utf-8")

        # 2. Check 4-byte BE or LE length prefix (common in Python/JS LSB encoders)
        for endian in (">I", "<I"):
            pref_len = struct.unpack(endian, header_bytes[:4])[0]
            if 4 <= pref_len <= 512 and (4 + pref_len) * 8 <= flat.size:
                msg_bits = (flat[32 : (4 + pref_len) * 8] & 1).astype(np.uint8)
                msg_bytes = np.packbits(msg_bits, bitorder=bitorder).tobytes()
                if all((32 <= b <= 126) or b in (9, 10, 13) for b in msg_bytes):
                    text = msg_bytes.decode("ascii", errors="ignore").strip()
                    if len(text) >= 4 and len(set(text)) > 1 and any(c.isalnum() for c in text):
                        return text

        # 3. Legacy / standard null-or-delimiter terminated ASCII LSB fallback
        max_legacy_bits = min(flat.size, 4096)
        legacy_bits = (flat[:max_legacy_bits] & 1).astype(np.uint8)
        legacy_bytes = np.packbits(legacy_bits, bitorder=bitorder).tobytes()

        # 3A. Fernet ('gAAAAA...') or OpenSSL/CryptoJS AES ('U2FsdGVkX1') base64 token
        # Search within first 64 bytes in case a custom header/length prefix precedes the token
        tok_pos = -1
        min_tok_len = 60
        for prefix, mlen in ((b"gAAAAA", 60), (b"U2FsdGVkX1", 24)):
            pos = legacy_bytes.find(prefix, 0, 64)
            if pos != -1:
                tok_pos = pos
                min_tok_len = mlen
                break
        if tok_pos != -1:
            b64_chars = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_-")
            end_f = tok_pos
            while end_f < len(legacy_bytes) and legacy_bytes[end_f] in b64_chars:
                if legacy_bytes[end_f] == ord("="):
                    while end_f < len(legacy_bytes) and legacy_bytes[end_f] == ord("="):
                        end_f += 1
                    break
                end_f += 1
            tok_len = end_f - tok_pos
            if tok_len >= min_tok_len:
                usable = tok_len - (tok_len % 4)
                if usable >= min_tok_len:
                    return legacy_bytes[tok_pos : tok_pos + usable].decode("ascii", errors="ignore")

        # 3B. Bit-level unaligned search for Fernet ('gAAAAA') in first 2048 bits
        if bitorder == "big" and flat.size >= 512:
            raw_bits_str = "".join("1" if b else "0" for b in (flat[: min(flat.size, 2048)] & 1))
            g_bits = "011001110100000101000001010000010100000101000001"  # 'gAAAAA'
            bit_idx = raw_bits_str.find(g_bits)
            if bit_idx != -1:
                aligned_bits = (flat[bit_idx : min(flat.size, bit_idx + 4096)] & 1).astype(np.uint8)
                aligned_bytes = np.packbits(aligned_bits, bitorder="big").tobytes()
                b64_chars = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-=")
                end_b = 0
                while end_b < len(aligned_bytes) and aligned_bytes[end_b] in b64_chars:
                    if aligned_bytes[end_b] == ord("="):
                        while end_b < len(aligned_bytes) and aligned_bytes[end_b] == ord("="):
                            end_b += 1
                        break
                    end_b += 1
                usable = end_b - (end_b % 4)
                if usable >= 60:
                    return aligned_bytes[:usable].decode("ascii", errors="ignore")

        null_idx = legacy_bytes.find(b"\x00")
        raw_slice = legacy_bytes[:null_idx] if null_idx != -1 else legacy_bytes
        try:
            decoded_prefix = raw_slice.decode("ascii").strip()
            if decoded_prefix.startswith(_LEGACY_PREFIXES):
                return decoded_prefix
        except UnicodeDecodeError:
            pass

        # 4. Check ASCII "len:payload" format (e.g., "12:fresh bakery")
        colon_idx = legacy_bytes.find(b":", 0, 8)
        if colon_idx > 0 and legacy_bytes[:colon_idx].isdigit():
            l_val = int(legacy_bytes[:colon_idx].decode("ascii"))
            if 4 <= l_val <= 512 and colon_idx + 1 + l_val <= len(legacy_bytes):
                candidate = legacy_bytes[colon_idx + 1 : colon_idx + 1 + l_val]
                if all((32 <= b <= 126) or b in (9, 10, 13) for b in candidate):
                    text = candidate.decode("ascii", errors="ignore").strip()
                    if len(text) >= 4 and len(set(text)) > 1 and any(c.isalnum() for c in text):
                        return text

        # 5. Check explicitly terminated printable ASCII (null-byte or common stego delimiter)
        end_idx = null_idx
        for delim in _COMMON_DELIMITERS:
            d_idx = legacy_bytes.find(delim)
            if d_idx != -1 and (end_idx == -1 or d_idx < end_idx):
                end_idx = d_idx

        if end_idx >= 4:
            candidate = legacy_bytes[:end_idx]
            if all((32 <= b <= 126) or b in (9, 10, 13) for b in candidate):
                text = candidate.decode("ascii", errors="ignore").strip()
                if len(text) >= 4 and len(set(text)) > 1 and any(c.isalnum() for c in text):
                    return text

    # 6. Classic 9-bit-per-char (3-pixels-per-char, 9th bit = stop flag 1) LSB used by GeeksforGeeks/Python tutorials
    if flat.size >= 9 * 4:
        max_chars = min(512, flat.size // 9)
        chars_9 = []
        stopped_cleanly = False
        for idx in range(max_chars):
            chunk = flat[idx * 9 : idx * 9 + 9] & 1
            byte_val = 0
            for b in chunk[:8]:
                byte_val = (byte_val << 1) | int(b)
            if not ((32 <= byte_val <= 126) or byte_val in (9, 10, 13)):
                break
            chars_9.append(byte_val)
            if int(chunk[8]) == 1:
                stopped_cleanly = True
                break
        if stopped_cleanly and len(chars_9) >= 4:
            text = bytes(chars_9).decode("ascii", errors="ignore").strip()
            if len(text) >= 4 and len(set(text)) > 1 and any(c.isalnum() for c in text):
                return text

    # 7. 2-bit LSB (2 bits per channel) null/delimiter-terminated ASCII
    if flat.size >= 16:
        max_2bit = min(flat.size, 2048)
        pairs = (flat[:max_2bit] & 0x03).astype(np.uint8)
        n_bytes = pairs.size // 4
        if n_bytes >= 4:
            p4 = pairs[: n_bytes * 4].reshape(-1, 4)
            bytes_2bit = ((p4[:, 0] << 6) | (p4[:, 1] << 4) | (p4[:, 2] << 2) | p4[:, 3]).tobytes()
            end_2 = bytes_2bit.find(b"\x00")
            for delim in _COMMON_DELIMITERS:
                d_idx = bytes_2bit.find(delim)
                if d_idx != -1 and (end_2 == -1 or d_idx < end_2):
                    end_2 = d_idx
            if end_2 >= 4:
                cand2 = bytes_2bit[:end_2]
                if all((32 <= b <= 126) or b in (9, 10, 13) for b in cand2):
                    text = cand2.decode("ascii", errors="ignore").strip()
                    if len(text) >= 4 and len(set(text)) > 1 and any(c.isalnum() for c in text):
                        return text

    return ""


def _candidate_streams(img: np.ndarray):
    """Yields 1D channel streams in BGR, RGB, BGRA/RGBA, and single-channel orders."""
    if img.ndim == 2:
        yield img.reshape(-1)
        return

    channels = img.shape[2] if img.ndim == 3 else 0
    if channels == 3:
        yield img.reshape(-1)  # BGR (OpenCV default)
        yield img[:, :, [2, 1, 0]].reshape(-1)  # RGB (Pillow / web tools)
        yield img[:, :, 0].reshape(-1)
        yield img[:, :, 1].reshape(-1)
        yield img[:, :, 2].reshape(-1)
        yield img[::-1, :, [2, 1, 0]].reshape(-1)  # Bottom-up RGB
        yield img.transpose(1, 0, 2)[:, :, [2, 1, 0]].reshape(-1)  # Column-major RGB
    elif channels == 4:
        yield img[:, :, :3].reshape(-1)  # BGR (3-ch)
        yield img[:, :, [2, 1, 0]].reshape(-1)  # RGB (3-ch)
        yield img.reshape(-1)  # BGRA (4-ch)
        yield img[:, :, [2, 1, 0, 3]].reshape(-1)  # RGBA (4-ch)
        yield img[:, :, 0].reshape(-1)
        yield img[:, :, 1].reshape(-1)
        yield img[:, :, 2].reshape(-1)
    else:
        yield img.reshape(-1)


def _extract_file_metadata_stego(image_path: Path) -> str:
    """Extracts hidden steganography text from PNG tEXt/iTXt chunks or JPEG COM/EXIF/EOI-trailer."""
    try:
        raw = image_path.read_bytes()
    except Exception:
        return ""

    # 1. JPEG COM (0xFFFE), EXIF UserComment/ImageDescription, and post-EOI trailer
    if raw[:3] == b"\xff\xd8\xff":
        i = 2
        while i + 4 <= len(raw):
            if raw[i] != 0xFF:
                break
            marker = raw[i + 1]
            if marker in (0xDA, 0xD9):
                break
            if marker == 0x00 or (0xD0 <= marker <= 0xD7):
                i += 2
                continue
            seg_len = struct.unpack(">H", raw[i + 2 : i + 4])[0]
            if seg_len < 2 or i + 2 + seg_len > len(raw):
                break
            if marker == 0xFE and seg_len > 2:
                seg = raw[i + 4 : i + 2 + seg_len]
                if seg.startswith(b"DLS1:"):
                    return seg[5:].decode("utf-8", errors="ignore").strip()
                txt = seg.replace(b"\x00", b"").decode("utf-8", errors="ignore").strip()
                if (
                    len(txt) >= 4
                    and len(set(txt)) > 1
                    and any(c.isalnum() for c in txt)
                    and not txt.lower().startswith(("crea", "lavc", "gd-jpeg", "intel"))
                ):
                    return txt
            i += 2 + seg_len

        # Check PIL EXIF tags (ImageDescription=270, UserComment=37510)
        try:
            from PIL import Image, ExifTags
            with Image.open(image_path) as im:
                exif = im.getexif()
                if exif:
                    for tag_id in (37510, 270, 40092):
                        val = exif.get(tag_id)
                        if isinstance(val, bytes):
                            if val.startswith(b"ASCII\x00\x00\x00"):
                                val = val[8:]
                            val = val.replace(b"\x00", b"").decode("utf-8", errors="ignore").strip()
                        if isinstance(val, str):
                            val = val.strip()
                            if val.startswith("DLS1:"):
                                return val[5:].strip()
                            if len(val) >= 4 and len(set(val)) > 1 and any(c.isalnum() for c in val):
                                return val
        except Exception:
            pass

        # Check post-EOI (0xFFD9) trailer
        eoi = raw.rfind(b"\xff\xd9")
        if eoi != -1 and eoi + 2 < len(raw):
            trailer = raw[eoi + 2 :]
            if trailer.startswith(_STEGO_MAGIC) and len(trailer) >= 12:
                p_len = struct.unpack(">I", trailer[4:8])[0]
                if 0 < p_len <= len(trailer) - 12:
                    utf8_bytes = trailer[8 : 8 + p_len]
                    stored_crc = struct.unpack(">I", trailer[8 + p_len : 12 + p_len])[0]
                    if (zlib.crc32(utf8_bytes) & 0xFFFFFFFF) == stored_crc:
                        return utf8_bytes.decode("utf-8", errors="ignore")
            txt = trailer.replace(b"\x00", b"").decode("utf-8", errors="ignore").strip()
            if len(txt) >= 4 and len(set(txt)) > 1 and any(c.isalnum() for c in txt):
                return txt

    # 2. PNG tEXt / iTXt / zTXt metadata chunks
    if raw[:8] == b"\x89PNG\r\n\x1a\n":
        try:
            from PIL import Image
            ignored = {
                "dpi",
                "icc_profile",
                "gamma",
                "srgb",
                "software",
                "xml:com.adobe.xmp",
                "aspect",
                "chromaticity",
                "creation time",
                "timestamp",
            }
            with Image.open(image_path) as im:
                for k, v in (im.info or {}).items():
                    kl = str(k).lower()
                    if kl in ignored or kl.startswith(("date:", "exif:", "png:", "tiff:")):
                        continue
                    if isinstance(v, str):
                        val = v.strip()
                        if val.startswith("DLS1:"):
                            return val[5:].strip()
                        if len(val) >= 4 and len(set(val)) > 1 and any(c.isalnum() for c in val):
                            return val
        except Exception:
            pass

    return ""


def decrypt_fernet_token(token: str, fernet_key: str) -> str:
    """Decrypts a Fernet token ('gAAAAA...') using a raw Fernet key or password-derived Fernet key."""
    import base64
    from cryptography.fernet import Fernet

    key_or_pass = fernet_key.strip()
    tok_bytes = token.strip().encode("utf-8")

    candidate_keys = [key_or_pass.encode("utf-8")]
    # Derive Fernet key from plain password via SHA-256 and common PBKDF2 salts
    candidate_keys.append(base64.urlsafe_b64encode(hashlib.sha256(key_or_pass.encode("utf-8")).digest()))
    for salt in (b"", b"salt", b"doculens", b"stego"):
        dk = hashlib.pbkdf2_hmac("sha256", key_or_pass.encode("utf-8"), salt, 100_000, dklen=32)
        candidate_keys.append(base64.urlsafe_b64encode(dk))

    last_err: Optional[Exception] = None
    for k in candidate_keys:
        try:
            return Fernet(k).decrypt(tok_bytes).decode("utf-8")
        except Exception as exc:
            last_err = exc
    raise ValueError(f"Unable to decrypt Fernet token with provided key/password: {last_err}")


def decrypt_openssl_aes(b64_token: str, password: str) -> str:
    """Decrypts OpenSSL / CryptoJS 'Salted__' ('U2FsdGVkX1...') AES-256-CBC base64 payloads."""
    import base64
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives import padding

    raw = base64.b64decode(b64_token.strip())
    if not raw.startswith(b"Salted__") or len(raw) < 24:
        raise ValueError("Not an OpenSSL Salted__ AES payload")
    salt = raw[8:16]
    ciphertext = raw[16:]
    pw = password.encode("utf-8")

    # EVP_BytesToKey (MD5) for 32-byte key + 16-byte IV
    d = b""
    prev = b""
    while len(d) < 48:
        prev = hashlib.md5(prev + pw + salt).digest()
        d += prev
    key, iv = d[:32], d[32:48]

    cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
    dec = cipher.decryptor()
    padded = dec.update(ciphertext) + dec.finalize()
    unpadder = padding.PKCS7(128).unpadder()
    plain = unpadder.update(padded) + unpadder.finalize()
    return plain.decode("utf-8")


def decrypt_stego_payload(extracted: str, password_or_key: Optional[str] = None) -> tuple[str, str]:
    """
    Attempts to decrypt an extracted stego payload using all supported encryption schemes:
    1. Fernet ('gAAAAA...') with raw Fernet key or SHA256/PBKDF2 password derivation
    2. OpenSSL / CryptoJS AES-256-CBC ('U2FsdGVkX1...') with password
    3. XOR cipher with password (on plain or base64 text)
    4. Plain Base64 decoding (when extracted text is valid base64 of printable UTF-8)
    Returns (plaintext_or_token, format_label).
    """
    import base64

    val = (extracted or "").strip()
    if not val:
        return "", "None"

    pwd = (password_or_key or "").strip()

    if val.startswith("gAAAAA"):
        if pwd:
            try:
                return decrypt_fernet_token(val, pwd), "Fernet Decrypted"
            except Exception:
                return val, "Fernet Token Found (Invalid Key/Password)"
        return val, "Fernet Token Found (Enter Key/Password to decrypt)"

    if val.startswith("U2FsdGVkX1"):
        if pwd:
            try:
                return decrypt_openssl_aes(val, pwd), "AES-256-CBC (OpenSSL/CryptoJS) Decrypted"
            except Exception:
                return val, "AES Encrypted Token Found (Invalid Password)"
        return val, "AES Encrypted Token Found (Enter Password to decrypt)"

    # Optional XOR decryption if password is supplied
    if pwd:
        try:
            raw_bytes = base64.b64decode(val, validate=True) if len(val) % 4 == 0 else val.encode("utf-8")
            pw_bytes = pwd.encode("utf-8")
            xored = bytes(b ^ pw_bytes[i % len(pw_bytes)] for i, b in enumerate(raw_bytes))
            if all((32 <= b <= 126) or b in (9, 10, 13) for b in xored):
                decoded = xored.decode("utf-8", errors="ignore").strip()
                if len(decoded) >= 4 and any(c.isalnum() for c in decoded):
                    return decoded, "XOR Decrypted"
        except Exception:
            pass

    # Auto-decode Base64 if it cleanly yields readable ASCII/UTF-8 text
    if len(val) >= 8 and len(val) % 4 == 0 and all(c in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=" for c in val):
        try:
            b64_out = base64.b64decode(val, validate=True).decode("utf-8")
            if len(b64_out.strip()) >= 4 and all(32 <= ord(c) <= 126 or c in "\t\n\r" for c in b64_out):
                return b64_out.strip(), "Base64 + LSB Decoded"
        except Exception:
            pass

    return val, "Server Stego Engine"


def extract_stego_text(
    image_input: Union[str, Path, np.ndarray],
    fernet_key: Optional[str] = None,
) -> str:
    """
    Extracts hidden steganography payload from PNG, BMP, or JPEG images.
    Supports:
    1. Pixel LSBs (BGR, RGB, BGRA, RGBA, single-channel; MSB-first & LSB-first):
       DLS1, Fernet ('gAAAAA...'), 4-byte length prefix, 'len:payload', ED25519_SIG:/ZK_HMAC, and null/delimiter-terminated ASCII.
    2. JPEG COM comments, EXIF UserComment/ImageDescription, and post-EOI trailers.
    3. PNG tEXt/iTXt/zTXt chunks.
    If a Fernet token is extracted and fernet_key is provided, decrypts it automatically.
    Returns decoded text or "" if no valid payload is present.
    """
    try:
        if isinstance(image_input, (str, Path)):
            p = Path(image_input)
            img = cv2.imread(str(p), cv2.IMREAD_UNCHANGED)
        else:
            p = None
            img = image_input

        extracted = ""
        if img is not None and img.size > 0:
            for stream in _candidate_streams(img):
                extracted = _extract_from_flat_stream(stream)
                if extracted:
                    break

        if not extracted and p is not None and p.is_file():
            extracted = _extract_file_metadata_stego(p)

        if extracted and extracted.startswith("gAAAAA") and fernet_key and fernet_key.strip():
            try:
                return decrypt_fernet_token(extracted, fernet_key)
            except Exception:
                return extracted
        return extracted
    except Exception:
        return ""


def embed_stego_text(
    image_input: Union[str, Path, np.ndarray],
    text: str,
    output_path: Optional[Union[str, Path]] = None,
) -> np.ndarray:
    """
    Embeds hidden UTF-8 text payload into PNG/BMP pixel LSBs (DLS1 format) or
    into JPEG COM (0xFFFE) + post-EOI DLS1 trailer when output_path is .jpg/.jpeg.
    """
    if isinstance(image_input, (str, Path)):
        in_path = Path(image_input)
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
        p.parent.mkdir(parents=True, exist_ok=True)
        if p.suffix.lower() in (".jpg", ".jpeg"):
            # Encode lossless-compatible JPEG with COM (0xFFFE) segment + DLS1 post-EOI trailer
            ok, enc = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), 95])
            if not ok:
                raise ValueError("Failed to encode JPEG for steganography embedding")
            jpg_bytes = enc.tobytes()
            com_payload = b"DLS1:" + utf8_bytes
            com_seg = b"\xff\xfe" + struct.pack(">H", len(com_payload) + 2) + com_payload
            # Insert COM right after SOI (0xFFD8) and append DLS1 packet after EOI
            out_bytes = jpg_bytes[:2] + com_seg + jpg_bytes[2:] + packet
            p.write_bytes(out_bytes)
        else:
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
