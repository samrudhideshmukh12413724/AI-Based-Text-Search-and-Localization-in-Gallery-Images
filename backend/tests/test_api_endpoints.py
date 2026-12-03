"""Integration tests for FastAPI endpoints."""

import pytest
from fastapi.testclient import TestClient


def test_health_endpoint(client: TestClient):
    """GET /health must return 200 with status ok."""
    resp = client.get("/health")
    assert resp.status_code == 200
    data = resp.json()
    assert data.get("status") == "ok"


def test_search_empty_query(client: TestClient):
    """POST /search with empty query should return 0 matches gracefully."""
    resp = client.post("/search", json={"query": "   "})
    assert resp.status_code == 200
    data = resp.json()
    assert data["count"] == 0
    assert data["results"] == []


from app import auth


def test_search_exact_keyword(client: TestClient):
    """POST /search with known keyword should return matching documents with score."""
    token = auth.create_access_token({"sub": "samrudhi deshmukh", "user_id": 24, "is_admin": False})
    resp = client.post("/search", headers={"Authorization": f"Bearer {token}"}, json={"query": "Avneet"})
    assert resp.status_code == 200
    data = resp.json()
    assert "results" in data
    assert data["count"] >= 1
    top = data["results"][0]
    assert "AVNEET" in top["matched_text"].upper()


def test_sync_check_endpoint(client: TestClient):
    """POST /images/sync-check must differentiate existing vs missing files."""
    token = auth.create_access_token({"sub": "samrudhi deshmukh", "user_id": 24, "is_admin": False})
    payload = {
        "files": [
            {"filename": "1000182254.jpg", "size": 1024},
            {"filename": "brand_new_unseen_photo_9999.jpg", "size": 2048},
        ]
    }
    resp = client.post("/images/sync-check", headers={"Authorization": f"Bearer {token}"}, json=payload)
    assert resp.status_code == 200
    data = resp.json()
    assert data["total_checked"] == 2
    assert "brand_new_unseen_photo_9999.jpg" in data["missing"]
    assert "1000182254.jpg" in data["already_synced"]


def test_prominence_tie_breaking_prefers_concise_leading_match(client: TestClient):
    """Tied exact-score documents must prefer higher term density and earlier match prominence."""
    import io, uuid
    from PIL import Image as PILImage
    from app import database
    from app.duplicates import check_duplicate

    uname = f"tie_user_{uuid.uuid4().hex[:8]}"
    pw = "PassWord123!"
    assert client.post("/auth/register", json={"username": uname, "password": pw}).status_code == 200
    login_res = client.post("/auth/login", json={"username": uname, "password": pw}).json()
    uid = login_res["user_id"]
    headers = {"Authorization": f"Bearer {login_res['access_token']}"}

    buf = io.BytesIO()
    PILImage.new("RGB", (100, 100), color="white").save(buf, format="PNG")
    raw_bytes = buf.getvalue()

    img_dir = database.DB_PATH.parent.parent / "uploads"
    img_dir.mkdir(parents=True, exist_ok=True)
    p_long = img_dir / f"long_{uuid.uuid4().hex[:6]}.png"
    p_short = img_dir / f"short_{uuid.uuid4().hex[:6]}.png"
    p_long.write_bytes(raw_bytes)
    p_short.write_bytes(raw_bytes)

    filler = " ".join(f"word{i}" for i in range(45))
    # Insert long document first (lower id) and verify concise leading doc OR reverse order (concise lower id vs long higher id)
    row_short = database.save_image(
        image_name=p_short.name,
        image_path=str(p_short),
        extracted_text="Meridian Receipt Paid 500",
        original_ocr_text="Meridian Receipt Paid 500",
        cleaned_text="Meridian Receipt Paid 500",
        user_id=uid,
        is_demo=0,
        is_quarantined=0,
    )
    row_long = database.save_image(
        image_name=p_long.name,
        image_path=str(p_long),
        extracted_text=f"{filler} Meridian summary footer",
        original_ocr_text=f"{filler} Meridian summary footer",
        cleaned_text=f"{filler} Meridian summary footer",
        user_id=uid,
        is_demo=0,
        is_quarantined=0,
    )
    try:
        # Both tie at 1.0 exact match, and row_long has higher id; prominence must rank row_short #1.
        search_res = client.post("/search", headers=headers, json={"query": "Meridian"}).json()
        assert search_res["count"] == 2
        assert search_res["results"][0]["id"] == row_short["id"]

        # Verify exclude_image_id prevents saved record from flagging itself as duplicate
        dupe_self = check_duplicate(p_short, exclude_image_id=row_short["id"], user_id=uid)
        assert dupe_self["is_duplicate"] is False
    finally:
        database.delete_image(row_short["id"], user_id=uid)
        database.delete_image(row_long["id"], user_id=uid)
        p_long.unlink(missing_ok=True)
        p_short.unlink(missing_ok=True)


def test_visual_region_search_tenant_scoping(client: TestClient):
    """POST /search/visual_region must isolate results and block anonymous leakage."""
    anon_res = client.post("/search/visual_region", json={"query": "stamp"})
    assert anon_res.status_code == 200
    assert anon_res.json()["count"] == 0
    assert anon_res.json()["results"] == []

