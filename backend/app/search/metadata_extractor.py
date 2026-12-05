"""Image File & EXIF Metadata Extractor.

Extracts technical file properties and temporal metadata:
- File size (bytes)
- Dimensions (width, height)
- Image format (JPEG, PNG, WEBP)
- File modification timestamp
- Camera EXIF creation timestamp (if present)
- Primary resolved document date (OCR entities -> EXIF -> File timestamp)
"""

import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, Any, Optional
from PIL import Image, ExifTags


def _dms_to_decimal(dms_tuple: Any, ref: Any) -> Optional[float]:
    """Converts EXIF DMS rational triplets and N/S/E/W ref to signed decimal degrees."""
    try:
        if not dms_tuple or len(dms_tuple) != 3:
            return None

        def _to_float(v: Any) -> float:
            if isinstance(v, (tuple, list)) and len(v) == 2:
                return float(v[0]) / float(v[1]) if float(v[1]) != 0 else 0.0
            return float(v)

        deg = _to_float(dms_tuple[0])
        minutes = _to_float(dms_tuple[1])
        seconds = _to_float(dms_tuple[2])
        dec = deg + (minutes / 60.0) + (seconds / 3600.0)
        ref_str = str(ref or "").strip().upper()
        if ref_str in ("S", "W"):
            dec = -abs(dec)
        elif ref_str in ("N", "E"):
            dec = abs(dec)
        return round(dec, 6)
    except Exception:
        return None


def _extract_exif_gps(exif_data: Any) -> tuple[Optional[float], Optional[float]]:
    """Extracts signed (latitude, longitude) from EXIF GPSInfo IFD (tag 34853)."""
    try:
        gps_ifd = None
        if hasattr(exif_data, "get_ifd"):
            try:
                gps_ifd = exif_data.get_ifd(34853)
            except Exception:
                gps_ifd = None
        if not gps_ifd and 34853 in exif_data and isinstance(exif_data[34853], dict):
            gps_ifd = exif_data[34853]
        if not gps_ifd or not isinstance(gps_ifd, dict):
            return None, None

        lat = _dms_to_decimal(gps_ifd.get(2), gps_ifd.get(1))
        lon = _dms_to_decimal(gps_ifd.get(4), gps_ifd.get(3))
        if lat is not None and lon is not None and -90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0:
            return lat, lon
    except Exception:
        pass
    return None, None


def extract_image_metadata(image_path: str | Path, entities: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    """
    Extracts comprehensive technical, EXIF (date + GPS), and resolved temporal metadata from an image.
    """
    path = Path(image_path)
    if not path.exists():
        return {
            "file_size_bytes": 0,
            "image_width": 0,
            "image_height": 0,
            "file_format": "",
            "file_modified_at": "",
            "exif_created_at": "",
            "primary_date": "",
            "gps_latitude": None,
            "gps_longitude": None,
        }

    # 1. File stats
    stat = path.stat()
    file_size = stat.st_size
    file_mod = datetime.fromtimestamp(stat.st_mtime, tz=timezone.utc).isoformat()

    # 2. Image dimensions & format via Pillow
    width = 0
    height = 0
    img_fmt = ""
    exif_date = ""
    gps_latitude: Optional[float] = None
    gps_longitude: Optional[float] = None

    try:
        with Image.open(path) as img:
            width, height = img.size
            img_fmt = img.format or path.suffix.lstrip(".").upper()

            # EXIF extraction
            try:
                exif_data = img.getexif()
                if exif_data:
                    # Tag 36867 = DateTimeOriginal, 306 = DateTime, 36868 = DateTimeDigitized
                    for tag_id in (36867, 306, 36868):
                        if tag_id in exif_data:
                            raw_exif_dt = str(exif_data[tag_id]).strip()
                            # EXIF dates are typically "YYYY:MM:DD HH:MM:SS"
                            parts = raw_exif_dt.split(" ")
                            if parts:
                                iso_d = parts[0].replace(":", "-")
                                if len(iso_d) == 10:
                                    exif_date = iso_d
                                    break
                    gps_latitude, gps_longitude = _extract_exif_gps(exif_data)
            except Exception:
                pass
    except Exception:
        pass

    # 3. Resolve primary document date:
    # Priority 1: Date printed on document (from OCR entities)
    # Priority 2: EXIF capture date
    # Priority 3: File modified date (YYYY-MM-DD)
    primary_date = ""
    if entities and entities.get("primary_date"):
        primary_date = entities["primary_date"]
    elif exif_date:
        primary_date = exif_date
    elif file_mod:
        primary_date = file_mod[:10]

    return {
        "file_size_bytes": file_size,
        "image_width": width,
        "image_height": height,
        "file_format": img_fmt,
        "file_modified_at": file_mod,
        "exif_created_at": exif_date,
        "primary_date": primary_date,
        "gps_latitude": gps_latitude,
        "gps_longitude": gps_longitude,
    }
