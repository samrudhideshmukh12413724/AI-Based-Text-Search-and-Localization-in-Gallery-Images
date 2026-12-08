"""Lightweight Crowd Counting & Face Detection/Similarity Module.

Uses OpenCV's built-in HOG people detector + Haar frontal-face cascade
paired with the existing CLIP ViT-B/32 VisualSearchEngine for zero-extra-RAM
crowd counting and face-crop similarity matching.
"""

import json
import os
from pathlib import Path
from typing import Any, Dict, List, Optional

import cv2
import numpy as np
from PIL import Image

from app import database

ROOT_DIR = Path(os.getenv("DOCULENS_ROOT", str(Path(__file__).resolve().parents[2])))
_CACHE_PATH = ROOT_DIR / "database" / "crowd_face_cache.json"

_hog: Optional[Any] = None
_face_cascade: Optional[Any] = None
_body_cascade: Optional[Any] = None
_face_vec_cache: Dict[int, List[Dict[str, Any]]] = {}


def _get_hog() -> Optional[Any]:
    global _hog
    if _hog is None and hasattr(cv2, "HOGDescriptor"):
        try:
            h = cv2.HOGDescriptor()
            h.setSVMDetector(cv2.HOGDescriptor_getDefaultPeopleDetector())
            _hog = h
        except Exception:
            _hog = None
    return _hog


def _get_body_cascade() -> Optional[Any]:
    global _body_cascade
    if _body_cascade is None:
        for name in ("haarcascade_fullbody.xml", "haarcascade_upperbody.xml"):
            xml = os.path.join(cv2.data.haarcascades, name)
            if os.path.isfile(xml):
                _body_cascade = cv2.CascadeClassifier(xml)
                break
    return _body_cascade


def _get_face_cascade() -> Optional[Any]:
    global _face_cascade
    if _face_cascade is None and hasattr(cv2, "CascadeClassifier"):
        xml = os.path.join(cv2.data.haarcascades, "haarcascade_frontalface_default.xml")
        if os.path.isfile(xml):
            _face_cascade = cv2.CascadeClassifier(xml)
    return _face_cascade


def _load_disk_cache() -> Dict[str, Any]:
    if _CACHE_PATH.is_file():
        try:
            return json.loads(_CACHE_PATH.read_text(encoding="utf-8"))
        except Exception:
            pass
    return {}


def _save_disk_cache(cache: Dict[str, Any]) -> None:
    try:
        _CACHE_PATH.parent.mkdir(parents=True, exist_ok=True)
        _CACHE_PATH.write_text(json.dumps(cache), encoding="utf-8")
    except Exception:
        pass


def detect_people_and_faces(image_path: Path) -> Dict[str, Any]:
    """Detects upright people (HOG) and frontal faces (Haar) in an image."""
    img = cv2.imread(str(image_path))
    if img is None or img.size == 0:
        return {"people_count": 0, "face_count": 0, "is_crowd": False, "person_boxes": [], "face_boxes": []}

    h, w = img.shape[:2]
    max_dim = 800
    scale = 1.0
    if max(h, w) > max_dim:
        scale = max_dim / float(max(h, w))
        work = cv2.resize(img, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA)
    else:
        work = img

    wh, ww = work.shape[:2]
    person_boxes: List[Dict[str, Any]] = []
    hog = _get_hog()
    if hog is not None:
        try:
            rects, weights = hog.detectMultiScale(
                work, winStride=(8, 8), padding=(8, 8), scale=1.08
            )
            for (rx, ry, rw, rh), wt in zip(rects, weights):
                if float(wt) < 0.6:
                    continue
                person_boxes.append({
                    "x": round(rx / ww, 4),
                    "y": round(ry / wh, 4),
                    "width": round(rw / ww, 4),
                    "height": round(rh / wh, 4),
                    "confidence": round(float(wt), 3),
                })
        except Exception:
            pass
    elif _get_body_cascade() is not None:
        try:
            gray_b = cv2.equalizeHist(cv2.cvtColor(work, cv2.COLOR_BGR2GRAY))
            bodies = _get_body_cascade().detectMultiScale(gray_b, scaleFactor=1.1, minNeighbors=3, minSize=(40, 40))
            for (rx, ry, rw, rh) in bodies:
                person_boxes.append({
                    "x": round(rx / ww, 4),
                    "y": round(ry / wh, 4),
                    "width": round(rw / ww, 4),
                    "height": round(rh / wh, 4),
                    "confidence": 0.75,
                })
        except Exception:
            pass

    face_boxes: List[Dict[str, Any]] = []
    cascade = _get_face_cascade()
    if cascade is not None:
        try:
            gray = cv2.cvtColor(work, cv2.COLOR_BGR2GRAY)
            gray = cv2.equalizeHist(gray)
            faces = cascade.detectMultiScale(
                gray, scaleFactor=1.08, minNeighbors=3, minSize=(20, 20)
            )
            for (fx, fy, fw, fh) in faces:
                face_boxes.append({
                    "x": round(fx / ww, 4),
                    "y": round(fy / wh, 4),
                    "width": round(fw / ww, 4),
                    "height": round(fh / wh, 4),
                })

            # Also check profile faces and deduplicate overlapping boxes
            prof_xml = os.path.join(cv2.data.haarcascades, "haarcascade_profileface.xml")
            if os.path.isfile(prof_xml) and hasattr(cv2, "CascadeClassifier"):
                p_cas = cv2.CascadeClassifier(prof_xml)
                p_faces = p_cas.detectMultiScale(gray, scaleFactor=1.08, minNeighbors=3, minSize=(20, 20))
                for (fx, fy, fw, fh) in p_faces:
                    cand = {
                        "x": round(fx / ww, 4),
                        "y": round(fy / wh, 4),
                        "width": round(fw / ww, 4),
                        "height": round(fh / wh, 4),
                    }
                    overlaps = any(
                        max(0.0, min(cand["x"] + cand["width"], b["x"] + b["width"]) - max(cand["x"], b["x"]))
                        * max(0.0, min(cand["y"] + cand["height"], b["y"] + b["height"]) - max(cand["y"], b["y"]))
                        > 0.30 * min(cand["width"] * cand["height"], b["width"] * b["height"])
                        for b in face_boxes
                    )
                    if not overlaps:
                        face_boxes.append(cand)
        except Exception:
            pass

    people_count = max(len(person_boxes), len(face_boxes))
    return {
        "people_count": people_count,
        "face_count": len(face_boxes),
        "is_crowd": people_count >= 3,
        "person_boxes": person_boxes,
        "face_boxes": face_boxes,
    }


def _get_or_compute_counts(row: Dict[str, Any], disk_cache: Dict[str, Any]) -> Dict[str, Any]:
    img_id = str(row["id"])
    p = Path(row["image_path"])
    if not p.is_file():
        return {"people_count": 0, "face_count": 0, "is_crowd": False, "person_boxes": [], "face_boxes": []}
    mtime = int(p.stat().st_mtime)
    cached = disk_cache.get(img_id)
    if cached and cached.get("mtime") == mtime:
        return cached["data"]
    data = detect_people_and_faces(p)
    disk_cache[img_id] = {"mtime": mtime, "data": data}
    return data


def search_crowd_images(
    user_id: Optional[int] = None,
    min_people: int = 2,
    limit: int = 25,
) -> Dict[str, Any]:
    """Finds images containing >= min_people people/faces and returns crowd counts."""
    rows = database.list_images(user_id=user_id)
    disk_cache = _load_disk_cache()
    before_len = len(disk_cache)

    results: List[Dict[str, Any]] = []
    for row in rows:
        info = _get_or_compute_counts(row, disk_cache)
        if info["people_count"] >= min_people:
            boxes = [
                {
                    "type": "crowd_person",
                    "label": f"Person ({info['people_count']} detected)",
                    "confidence": 0.9,
                    "bbox": b,
                    "normalized_bbox": b,
                }
                for b in (info["face_boxes"] or info["person_boxes"])[:8]
            ]
            results.append({
                "id": row["id"],
                "image_id": row["id"],
                "image_name": row["image_name"],
                "image_path": row["image_path"],
                "image_url": f"/uploads/{row['image_name']}",
                "matched_text": f"Crowd Detected: {info['people_count']} people ({info['face_count']} faces)",
                "extracted_text": row.get("extracted_text", ""),
                "similarity_score": round(min(0.99, 0.50 + 0.08 * info["people_count"]), 3),
                "search_type": "crowd",
                "crowd_count": info["people_count"],
                "face_count": info["face_count"],
                "visual_objects": boxes,
                "has_visual_objects": bool(boxes),
                "indexing_status": row.get("indexing_status", "completed"),
                "file_size_bytes": row.get("file_size_bytes", 0),
                "image_width": row.get("image_width", 0),
                "image_height": row.get("image_height", 0),
            })

    if len(disk_cache) != before_len:
        _save_disk_cache(disk_cache)

    results.sort(key=lambda x: (x["crowd_count"], x["similarity_score"]), reverse=True)
    results = results[:limit]
    return {
        "search_type": "crowd",
        "count": len(results),
        "total_matches": len(results),
        "message": f"Found {len(results)} image(s) with {min_people}+ people.",
        "results": results,
    }


def _extract_face_crops_and_vecs(image_path: Path, face_boxes: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    if not face_boxes or not image_path.is_file():
        return []
    from app.visual_search import get_visual_search_engine

    pil_img = Image.open(image_path).convert("RGB")
    w, h = pil_img.size
    crops = []
    valid_boxes = []
    for fb in face_boxes[:5]:
        x1 = max(0, int(fb["x"] * w))
        y1 = max(0, int(fb["y"] * h))
        x2 = min(w, int((fb["x"] + fb["width"]) * w))
        y2 = min(h, int((fb["y"] + fb["height"]) * h))
        if x2 - x1 >= 20 and y2 - y1 >= 20:
            crops.append(pil_img.crop((x1, y1, x2, y2)))
            valid_boxes.append(fb)
    if not crops:
        return []

    vecs = get_visual_search_engine().encode_crops(crops)
    return [{"bbox": b, "vec": vecs[i]} for i, b in enumerate(valid_boxes)]


def search_similar_faces(
    ref_bytes: Optional[bytes] = None,
    source_image_id: Optional[int] = None,
    user_id: Optional[int] = None,
    min_similarity: float = 0.58,
    limit: int = 20,
) -> Dict[str, Any]:
    """Detects a face in the reference image and finds similar face crops across tenant images."""
    from app.visual_search import get_visual_search_engine

    ref_vec: Optional[np.ndarray] = None
    if ref_bytes:
        arr = np.frombuffer(ref_bytes, dtype=np.uint8)
        bgr = cv2.imdecode(arr, cv2.IMREAD_COLOR)
        if bgr is None:
            return {"search_type": "face", "count": 0, "results": [], "message": "Invalid reference image."}
        cascade = _get_face_cascade()
        rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
        pil_ref = Image.fromarray(rgb)
        crop = pil_ref
        if cascade is not None:
            gray = cv2.equalizeHist(cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY))
            faces = cascade.detectMultiScale(gray, scaleFactor=1.12, minNeighbors=5, minSize=(28, 28))
            if len(faces) > 0:
                fx, fy, fw, fh = max(faces, key=lambda f: f[2] * f[3])
                crop = pil_ref.crop((int(fx), int(fy), int(fx + fw), int(fy + fh)))
        ref_vec = get_visual_search_engine().encode_crops([crop])[0]
    elif source_image_id is not None:
        src_row = database.get_image_by_id(source_image_id, user_id=user_id)
        if not src_row:
            return {"search_type": "face", "count": 0, "results": [], "message": "Source image not found."}
        disk_cache = _load_disk_cache()
        info = _get_or_compute_counts(src_row, disk_cache)
        items = _extract_face_crops_and_vecs(Path(src_row["image_path"]), info["face_boxes"])
        if not items:
            return {"search_type": "face", "count": 0, "results": [], "message": "No frontal face detected in source image."}
        ref_vec = items[0]["vec"]
    else:
        return {"search_type": "face", "count": 0, "results": [], "message": "Provide a reference face image or source_image_id."}

    rows = database.list_images(user_id=user_id)
    disk_cache = _load_disk_cache()
    before_len = len(disk_cache)

    results: List[Dict[str, Any]] = []
    for row in rows:
        iid = row["id"]
        if source_image_id is not None and iid == source_image_id:
            continue
        info = _get_or_compute_counts(row, disk_cache)
        if not info["face_boxes"]:
            continue
        if iid not in _face_vec_cache:
            _face_vec_cache[iid] = _extract_face_crops_and_vecs(Path(row["image_path"]), info["face_boxes"])
        face_items = _face_vec_cache.get(iid, [])
        if not face_items:
            continue

        best_sim = -1.0
        best_box = None
        for fi in face_items:
            sim = float(np.dot(ref_vec, fi["vec"]))
            if sim > best_sim:
                best_sim = sim
                best_box = fi["bbox"]

        if best_sim >= min_similarity and best_box is not None:
            results.append({
                "id": iid,
                "image_id": iid,
                "image_name": row["image_name"],
                "image_path": row["image_path"],
                "image_url": f"/uploads/{row['image_name']}",
                "matched_text": f"Face Match (Similarity {best_sim:.2f}, {info['face_count']} face(s))",
                "extracted_text": row.get("extracted_text", ""),
                "similarity_score": round(best_sim, 3),
                "search_type": "face",
                "face_count": info["face_count"],
                "visual_objects": [{
                    "type": "face",
                    "label": f"Face Match ({best_sim:.2f})",
                    "confidence": round(best_sim, 3),
                    "bbox": best_box,
                    "normalized_bbox": best_box,
                }],
                "has_visual_objects": True,
                "indexing_status": row.get("indexing_status", "completed"),
                "file_size_bytes": row.get("file_size_bytes", 0),
                "image_width": row.get("image_width", 0),
                "image_height": row.get("image_height", 0),
            })

    if len(disk_cache) != before_len:
        _save_disk_cache(disk_cache)

    results.sort(key=lambda x: x["similarity_score"], reverse=True)
    results = results[:limit]
    return {
        "search_type": "face",
        "count": len(results),
        "total_matches": len(results),
        "message": f"Found {len(results)} image(s) with matching faces.",
        "results": results,
    }
