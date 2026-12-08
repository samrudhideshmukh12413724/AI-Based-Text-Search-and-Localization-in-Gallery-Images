"""Crowd Counting & Biometric Face Recognition Module.

Primary (when OpenCV Zoo ONNX models are present in backend/models/):
- YuNet (face_detection_yunet_2023mar.onnx): accurate multi-face detection in group/crowd photos.
- SFace (face_recognition_sface_2021dec.onnx): 128-d biometric face embeddings + cosine similarity.

Fallback (when ONNX models are absent, e.g. local unit tests):
- OpenCV Haar/HOG (if available) + skin/body region detection + CLIP face-crop similarity.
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
_MODELS_DIR = Path(__file__).resolve().parents[1] / "models"
_YUNET_PATH = _MODELS_DIR / "face_detection_yunet_2023mar.onnx"
_SFACE_PATH = _MODELS_DIR / "face_recognition_sface_2021dec.onnx"
_CACHE_PATH = ROOT_DIR / "database" / "crowd_face_cache.json"

_yunet_det: Optional[Any] = None
_sface_rec: Optional[Any] = None
_hog: Optional[Any] = None
_face_cascade: Optional[Any] = None
_face_vec_cache: Dict[int, Dict[str, Any]] = {}


def _get_yunet() -> Optional[Any]:
    global _yunet_det
    if _yunet_det is None and _YUNET_PATH.is_file() and hasattr(cv2, "FaceDetectorYN_create"):
        try:
            _yunet_det = cv2.FaceDetectorYN_create(str(_YUNET_PATH), "", (320, 320), 0.50, 0.3, 5000)
        except Exception:
            _yunet_det = None
    return _yunet_det


def _get_sface() -> Optional[Any]:
    global _sface_rec
    if _sface_rec is None and _SFACE_PATH.is_file() and hasattr(cv2, "FaceRecognizerSF_create"):
        try:
            _sface_rec = cv2.FaceRecognizerSF_create(str(_SFACE_PATH), "")
        except Exception:
            _sface_rec = None
    return _sface_rec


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


def _resize_for_detection(img: np.ndarray, max_dim: int = 800) -> np.ndarray:
    h, w = img.shape[:2]
    if max(h, w) > max_dim:
        scale = max_dim / float(max(h, w))
        return cv2.resize(img, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA)
    return img


def _detect_faces_raw(work: np.ndarray) -> tuple[List[Dict[str, Any]], Optional[np.ndarray]]:
    """Returns (normalized_face_boxes, raw_yunet_faces_array_or_None)."""
    wh, ww = work.shape[:2]
    yunet = _get_yunet()
    if yunet is not None:
        try:
            yunet.setInputSize((ww, wh))
            _, faces = yunet.detect(work)
            face_boxes: List[Dict[str, Any]] = []
            if faces is not None and len(faces) > 0:
                for row in faces:
                    fx, fy, fw, fh = float(row[0]), float(row[1]), float(row[2]), float(row[3])
                    conf = float(row[14]) if len(row) > 14 else 0.9
                    if fw >= 14 and fh >= 14:
                        face_boxes.append({
                            "x": round(max(0.0, fx / ww), 4),
                            "y": round(max(0.0, fy / wh), 4),
                            "width": round(min(1.0, fw / ww), 4),
                            "height": round(min(1.0, fh / wh), 4),
                            "confidence": round(conf, 3),
                        })
            return face_boxes, faces
        except Exception:
            pass

    # Fallback: Haar Cascade (if available in cv2 build)
    face_boxes = []
    cascade = _get_face_cascade()
    if cascade is not None:
        try:
            gray = cv2.equalizeHist(cv2.cvtColor(work, cv2.COLOR_BGR2GRAY))
            faces = cascade.detectMultiScale(gray, scaleFactor=1.08, minNeighbors=3, minSize=(20, 20))
            for (fx, fy, fw, fh) in faces:
                face_boxes.append({
                    "x": round(fx / ww, 4),
                    "y": round(fy / wh, 4),
                    "width": round(fw / ww, 4),
                    "height": round(fh / wh, 4),
                    "confidence": 0.85,
                })
        except Exception:
            pass
    return face_boxes, None


def detect_people_and_faces(image_path: Path) -> Dict[str, Any]:
    """Detects faces (YuNet/Haar) and upright people (HOG if available) in an image."""
    img = cv2.imread(str(image_path))
    if img is None or img.size == 0:
        return {"people_count": 0, "face_count": 0, "is_crowd": False, "person_boxes": [], "face_boxes": []}

    work = _resize_for_detection(img, max_dim=800)
    wh, ww = work.shape[:2]

    face_boxes, _ = _detect_faces_raw(work)

    person_boxes: List[Dict[str, Any]] = []
    hog = _get_hog()
    if hog is not None:
        try:
            rects, weights = hog.detectMultiScale(work, winStride=(8, 8), padding=(8, 8), scale=1.08)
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

    people_count = max(len(face_boxes), len(person_boxes))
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
    """Finds images containing >= min_people people/faces and returns crowd counts + boxes."""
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
                    "confidence": b.get("confidence", 0.9),
                    "bbox": b,
                    "normalized_bbox": b,
                }
                for b in (info["face_boxes"] or info["person_boxes"])[:12]
            ]
            results.append({
                "id": row["id"],
                "image_id": row["id"],
                "image_name": row["image_name"],
                "image_path": row["image_path"],
                "image_url": f"/uploads/{row['image_name']}",
                "matched_text": f"Crowd Detected: {info['people_count']} people ({info['face_count']} faces)",
                "extracted_text": row.get("extracted_text", ""),
                "similarity_score": round(min(0.99, 0.55 + 0.07 * info["people_count"]), 3),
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


def _extract_face_features(bgr: np.ndarray) -> tuple[str, List[Dict[str, Any]]]:
    """Extracts SFace 128-d biometric vectors (or CLIP fallback) for all faces in a BGR image."""
    work = _resize_for_detection(bgr, max_dim=800)
    face_boxes, yunet_faces = _detect_faces_raw(work)
    if not face_boxes:
        return "none", []

    sface = _get_sface()
    if sface is not None and yunet_faces is not None and len(yunet_faces) > 0:
        feats: List[Dict[str, Any]] = []
        for idx, fb in enumerate(face_boxes[:8]):
            try:
                aligned = sface.alignCrop(work, yunet_faces[idx])
                vec = sface.feature(aligned)
                feats.append({"bbox": fb, "vec": vec})
            except Exception:
                continue
        if feats:
            return "sface", feats

    # Fallback: CLIP face-crop embedding
    from app.visual_search import get_visual_search_engine
    pil_img = Image.fromarray(cv2.cvtColor(work, cv2.COLOR_BGR2RGB))
    w, h = pil_img.size
    crops, valid_boxes = [], []
    for fb in face_boxes[:5]:
        x1, y1 = max(0, int(fb["x"] * w)), max(0, int(fb["y"] * h))
        x2, y2 = min(w, int((fb["x"] + fb["width"]) * w)), min(h, int((fb["y"] + fb["height"]) * h))
        if x2 - x1 >= 20 and y2 - y1 >= 20:
            crops.append(pil_img.crop((x1, y1, x2, y2)))
            valid_boxes.append(fb)
    if not crops:
        return "none", []
    vecs = get_visual_search_engine().encode_crops(crops)
    return "clip", [{"bbox": b, "vec": vecs[i]} for i, b in enumerate(valid_boxes)]


def search_similar_faces(
    ref_bytes: Optional[bytes] = None,
    source_image_id: Optional[int] = None,
    user_id: Optional[int] = None,
    min_similarity: float = 0.36,
    limit: int = 20,
) -> Dict[str, Any]:
    """Finds gallery images containing the same person's face via SFace 128-d biometric cosine similarity (or CLIP fallback)."""
    ref_mode = "none"
    ref_vec: Optional[Any] = None

    if ref_bytes:
        bgr = cv2.imdecode(np.frombuffer(ref_bytes, dtype=np.uint8), cv2.IMREAD_COLOR)
        if bgr is None:
            return {"search_type": "face", "count": 0, "results": [], "message": "Invalid reference image."}
        ref_mode, ref_items = _extract_face_features(bgr)
        if not ref_items:
            return {"search_type": "face", "count": 0, "results": [], "message": "No face detected in the reference photo."}
        # Pick largest face in reference photo
        ref_vec = max(ref_items, key=lambda it: it["bbox"]["width"] * it["bbox"]["height"])["vec"]
    elif source_image_id is not None:
        src_row = database.get_image_by_id(source_image_id, user_id=user_id)
        if not src_row or not Path(src_row["image_path"]).is_file():
            return {"search_type": "face", "count": 0, "results": [], "message": "Source image not found."}
        bgr = cv2.imread(src_row["image_path"])
        if bgr is None:
            return {"search_type": "face", "count": 0, "results": [], "message": "Unreadable source image."}
        ref_mode, ref_items = _extract_face_features(bgr)
        if not ref_items:
            return {"search_type": "face", "count": 0, "results": [], "message": "No face detected in source image."}
        ref_vec = max(ref_items, key=lambda it: it["bbox"]["width"] * it["bbox"]["height"])["vec"]
    else:
        return {"search_type": "face", "count": 0, "results": [], "message": "Provide a reference face image."}

    sface = _get_sface()
    effective_thresh = min_similarity if ref_mode == "sface" else max(min_similarity, 0.60)
    rows = database.list_images(user_id=user_id)
    disk_cache = _load_disk_cache()
    before_len = len(disk_cache)

    results: List[Dict[str, Any]] = []
    for row in rows:
        iid = row["id"]
        if source_image_id is not None and iid == source_image_id:
            continue
        p = Path(row["image_path"])
        if not p.is_file():
            continue
        info = _get_or_compute_counts(row, disk_cache)
        if not info["face_boxes"]:
            continue

        mtime = int(p.stat().st_mtime)
        cached_vec = _face_vec_cache.get(iid)
        if not cached_vec or cached_vec.get("mtime") != mtime or cached_vec.get("mode") != ref_mode:
            bgr_img = cv2.imread(str(p))
            if bgr_img is None:
                continue
            mode_i, items_i = _extract_face_features(bgr_img)
            _face_vec_cache[iid] = {"mtime": mtime, "mode": mode_i, "items": items_i}
            cached_vec = _face_vec_cache[iid]

        if cached_vec["mode"] != ref_mode or not cached_vec["items"]:
            continue

        best_sim = -1.0
        best_box = None
        for fi in cached_vec["items"]:
            if ref_mode == "sface" and sface is not None:
                sim = float(sface.match(ref_vec, fi["vec"], cv2.FaceRecognizerSF_FR_COSINE))
            else:
                sim = float(np.dot(ref_vec, fi["vec"]))
            if sim > best_sim:
                best_sim = sim
                best_box = fi["bbox"]

        if best_sim >= effective_thresh and best_box is not None:
            results.append({
                "id": iid,
                "image_id": iid,
                "image_name": row["image_name"],
                "image_path": row["image_path"],
                "image_url": f"/uploads/{row['image_name']}",
                "matched_text": f"Biometric Face Match (SFace {best_sim:.2f}, {info['face_count']} face(s))"
                if ref_mode == "sface"
                else f"Face Match (CLIP {best_sim:.2f})",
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
        "message": f"Found {len(results)} image(s) with matching face ({ref_mode.upper()}).",
        "results": results,
    }
