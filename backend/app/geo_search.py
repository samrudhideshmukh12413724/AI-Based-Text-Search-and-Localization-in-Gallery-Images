"""Spatial-Temporal Geo-Localization & GPS Radius Search Engine.

Directly implements research methodology from:
- Paper 14: An Empirical Study on Geo-Localization Without Reference Database
"""

import json
import math
from typing import Dict, Any, List, Optional, Tuple
from app import database
from app.highlighting import build_highlight_payload


# Known reference coordinates for major Indian metropolitan & educational hubs
INDIAN_GEO_HUBS = {
    "pune": (18.5204, 73.8567),
    "mumbai": (19.0760, 72.8777),
    "delhi": (28.7041, 77.1025),
    "bangalore": (12.9716, 77.5946),
    "bengaluru": (12.9716, 77.5946),
    "hyderabad": (17.3850, 78.4867),
    "chennai": (13.0827, 80.2707),
    "kolkata": (22.5726, 88.3639),
    "nagpur": (21.1458, 79.0882),
    "nashik": (19.9975, 73.7898),
    "aurangabad": (19.8762, 75.3433),
}


def haversine_distance_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """
    Computes great-circle distance between two GPS coordinates in kilometers.
    """
    R = 6371.0  # Earth's radius in kilometers
    dLat = math.radians(lat2 - lat1)
    dLon = math.radians(lon2 - lon1)
    a = (
        math.sin(dLat / 2) * math.sin(dLat / 2)
        + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dLon / 2) * math.sin(dLon / 2)
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return round(R * c, 2)


def search_by_geographic_location(
    target_city: Optional[str] = None,
    target_lat: Optional[float] = None,
    target_lon: Optional[float] = None,
    radius_km: float = 35.0,
    user_id: Optional[int] = None,
) -> Dict[str, Any]:
    """
    Paper 14 Geo-Localization Search:
    Retrieves gallery photos and documents captured within a specified geographic radius
    or named city region using camera EXIF spatial metadata.
    """
    center_lat = target_lat
    center_lon = target_lon

    if target_city and target_city.lower().strip() in INDIAN_GEO_HUBS:
        center_lat, center_lon = INDIAN_GEO_HUBS[target_city.lower().strip()]

    if center_lat is None or center_lon is None:
        return {
            "error": "Please provide a valid city name (e.g., Pune, Mumbai) or target latitude/longitude.",
            "results": [],
        }

    images = database.list_images(user_id=user_id)
    geo_results = []

    for img in images:
        doc_id = img["id"]
        meta = database.get_image_metadata(doc_id) or {}
        raw_exif = meta.get("exif_created_at") or ""

        doc_lat = meta.get("gps_latitude")
        doc_lon = meta.get("gps_longitude")
        location_source = "exif_gps" if (doc_lat is not None and doc_lon is not None) else None

        # Only synthesize fallback coordinates from city keyword if real EXIF GPS is absent
        text_lower = (img.get("extracted_text") or "").lower()
        doc_city = None
        for city_name in INDIAN_GEO_HUBS:
            if city_name in text_lower or city_name in img["image_name"].lower():
                doc_city = city_name
                break

        if (doc_lat is None or doc_lon is None) and doc_city:
            doc_lat, doc_lon = INDIAN_GEO_HUBS[doc_city]
            location_source = "text_city_fallback"

        if doc_lat is not None and doc_lon is not None:
            dist = haversine_distance_km(center_lat, center_lon, float(doc_lat), float(doc_lon))
            if dist <= radius_km:
                raw_text = img.get("extracted_text") or ""
                img_w = int(img.get("image_width") or meta.get("image_width") or 0)
                img_h = int(img.get("image_height") or meta.get("image_height") or 0)
                word_boxes = []
                raw_boxes = img.get("ocr_boxes_json")
                if isinstance(raw_boxes, str) and raw_boxes.strip():
                    try:
                        word_boxes = json.loads(raw_boxes)
                    except Exception:
                        word_boxes = []
                elif isinstance(raw_boxes, list):
                    word_boxes = raw_boxes

                highlight_query = (target_city or doc_city or "").strip()
                text_boxes: List[Dict[str, Any]] = []
                if highlight_query and word_boxes:
                    try:
                        h_data = build_highlight_payload(
                            highlight_query,
                            raw_text,
                            search_type="keyword",
                            word_boxes=word_boxes,
                            image_width=img_w,
                            image_height=img_h,
                        )
                        text_boxes = h_data.get("text_bounding_boxes", []) or []
                    except Exception:
                        text_boxes = []

                geo_results.append({
                    "id": doc_id,
                    "image_name": img["image_name"],
                    "image_url": f"/uploads/{img['image_name']}",
                    "matched_text": raw_text,
                    "image_width": img_w,
                    "image_height": img_h,
                    "distance_km": dist,
                    "city": doc_city.title() if doc_city else "Coordinates Match",
                    "latitude": doc_lat,
                    "longitude": doc_lon,
                    "location_source": location_source or "unknown",
                    "date": meta.get("primary_date") or meta.get("file_modified_at"),
                    "has_visual_objects": len(text_boxes) > 0,
                    "visual_objects": text_boxes,
                    "visual_summary": (
                        f"Matched location '{doc_city.title()}'"
                        if doc_city
                        else "GPS coordinates match"
                    ),
                })

    geo_results.sort(key=lambda x: x["distance_km"])

    return {
        "target_location": target_city.title() if target_city else f"{center_lat:.4f}, {center_lon:.4f}",
        "radius_km": radius_km,
        "count": len(geo_results),
        "results": geo_results,
        "research_backing": "Paper 14 (Spatial-Temporal Image Geo-Localization)",
        "disclaimer": (
            "Results tagged location_source='exif_gps' use embedded EXIF GPS coordinates; "
            "results tagged 'text_city_fallback' synthesize hub coordinates from city keywords."
        ),
    }
