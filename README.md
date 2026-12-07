---
title: DocuLens AI Backend
emoji: 🔍
colorFrom: indigo
colorTo: purple
sdk: docker
app_port: 7860
pinned: false
---

# DocuLens AI: Multi-Modal Document Intelligence & In-Gallery Visual Search Engine

[![Python](https://img.shields.io/badge/Python-3.11+-3776AB?style=for-the-badge&logo=python&logoColor=white)](https://python.org)
[![FastAPI](https://img.shields.io/badge/FastAPI-0.111.0-009688?style=for-the-badge&logo=fastapi&logoColor=white)](https://fastapi.tiangolo.com)
[![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?style=for-the-badge&logo=flutter&logoColor=white)](https://flutter.dev)
[![PyTorch](https://img.shields.io/badge/PyTorch-2.9.0-EE4C2C?style=for-the-badge&logo=pytorch&logoColor=white)](https://pytorch.org)
[![OpenCV](https://img.shields.io/badge/OpenCV-4.x-5C3EE8?style=for-the-badge&logo=opencv&logoColor=white)](https://opencv.org)
[![PyMuPDF](https://img.shields.io/badge/PyMuPDF-fitz-228B22?style=for-the-badge&logo=adobeacrobatreader&logoColor=white)](https://pymupdf.readthedocs.io)

A client-server document scanner, multi-modal retrieval engine, and verification platform designed for photographed receipts, identity cards, certificates, handwritten notes, QR payment codes, and multi-tenant document collections.

> **Engineering Verification Snapshot (Post-Phase 1, 1.5 & 2A Audits):**
> - **Backend Status:** Hardened and verified (`147 passed, 2 failed, 0 skipped` of `149` pytest tests).
> - **Mobile App Status:** Core `AuthScreen` → `MainShell` navigation (`DashboardTab`, `SearchTab`, `VaultTab`, `SettingsTab`) is functional for basic login, listing, search, and folder sync, while **Phase 2B recovery** is required for JWT persistence, `CameraScanScreen` URL parsing, `DocumentDetailScreen` hydration, and wiring backend-only features.
> - **Legacy Backup Note:** Earlier `phase2_backup/` and `phase5_backup/` directories have been removed from the workspace; version history is tracked in Git (`v5.1-verified-phase1.5`, commits `6ae4294` and `d74b362`).

---

## Verified Technology & Capabilities

### What Actually Runs Today (Backend)
- **Optical Character Recognition (`backend/app/ocr/`):**
  - **EasyOCR (`1.7.2`)** with `craft_mlt_25k`, `english_g2`, and `devanagari` models (`en`, `hi`, `mr`) on CPU.
  - Multi-orientation evaluation (`0°`, `90° CW`, conditional `90° CCW` & `180°`) with inverse polygon geometry transformation and IoU deduplication.
  - OpenCV 4-point contour perspective dewarping, morphological illumination normalization + CLAHE (`document_enhancer.py`), quality scoring (`quality.py`), and bilateral/CLAHE enhancement + optional affine deskew (`preprocessing.py`, `handwriting.py`).
  - *Note:* `paddleocr`, `pytesseract`, and `TrOCRRecognizer` have **zero active runtime callers**.
- **Search & Ranking (`backend/app/search/`, `semantic_search.py`, `visual_search.py`):**
  - Lexical exact, inflection, compound-OCR, and Damerau-Levenshtein typo-tolerant scoring (`exact_search.py`, `fuzzy_search.py`), plus prominence tie-breaking (`_tie_break_prominence` in `main.py`).
  - Dense semantic retrieval via **`sentence-transformers/all-MiniLM-L6-v2` (384-D)** + **`faiss-cpu` `IndexFlatIP(384)`** (`154/154` active DB docs synchronized 1:1).
  - Visual region retrieval via **`openai/clip-vit-base-patch32` (512-D)** + **`IndexFlatIP(512)`** (`visual_regions` currently covers `118/154` active docs) and **`Salesforce/blip-image-captioning-base`** scene captioning (`141/154` active docs).
  - *Note:* `images_fts` SQLite FTS5 (`database.search_images_fts5()`), `PositionalInvertedIndex`, `CustomHybridScorer.compute_hybrid_score()`, `EntropyAdaptiveMultiModalRanker` (inside `POST /search`), and `RelevanceFeedbackEngine` are standalone/unwired from the main `POST /search` fusion path.
- **QR, Entities, Duplicates & Auto-Linking:**
  - **OpenCV `QRCodeDetector`** (`visual_detector.py`) with 1.75x cubic upscaling + UPI, BharatQR EMVCo TLV, vCard, and SSRF-validated HTTP(S) payload enrichment (`qr_decoder.py`). (`pyzbar` is not used.)
  - Regex entity extraction (`entities/`), SHA-256 + 64-bit pHash duplicate detection/collapsing (`duplicates/`), and algorithmic identifier linking (`linking/linker.py` with Verhoeff D5, Luhn mod-10, PAN, auto-triggered on both sync `/upload` and async `SyncWorker`).
- **Forensics, Cryptography & Export (Backend-Only / Pending Active Mobile UI):**
  - PyMuPDF invisible OCR searchable PDF export (`/images/{id}/export-pdf`, `/images/export-multi-pdf`).
  - JPEG Q=90 Error Level Analysis (`/analyze-tampering/{id}`, `/patentable/forgery-localizer/{id}`).
  - Ed25519 LSB steganographic pixel-binding (`stego_crypto_binding.py`; writes PNG directly, creates `*_signed.png` sidecar for `.jpg`).
  - Signed predicate attestations (`zk_predicate_engine.py`: salted `SHA-256` + Ed25519 signature, **not** Schnorr NIZK).
  - Person appearance search & Re-ID (`person_search.py`: HSV skin contours + CLAHE + `64-D` 2D Haar DWT + CLIP `ViT-B/32`, **not** ResNet-50).

---

## System Architecture

```text
+-----------------------------------------------------------------------+
|                FLUTTER MOBILE APP (mobile_app/lib/)                   |
|  AuthScreen -> MainShell [DashboardTab | SearchTab | VaultTab | Set.] |
|  Upload Screens: CameraScanScreen | GalleryImportScreen | SyncFolder  |
|  Legacy/Orphaned (0 importers): home_screen.dart (4,262 L), search_screen |
+-----------------------------------+-----------------------------------+
                                    | REST (JSON / Multipart, Bearer / X-Guest-Session-ID)
                                    v
+-----------------------------------------------------------------------+
|             FASTAPI BACKEND (AI_Image_Search/backend/app/)            |
|  main.py (56 route decorators) | auth.py (bcrypt + HS256 JWT + Guest) |
|  sync_worker.py (2-worker PriorityQueue) | database.py (SQLite WAL)   |
|  Engines: EasyOCR, MiniLM+FAISS, CLIP, BLIP, OpenCV QR, ELA, PyMuPDF  |
+-----------------------------------+-----------------------------------+
                                    |
                                    v
+-----------------------------------------------------------------------+
|               PERSISTENCE (AI_Image_Search/database/)                 |
|  images.db (533 rows: 154 active, 379 quarantined; 169 users)         |
|  embeddings.pkl (154 x 384) + semantic_faiss.index (154 vectors)      |
|  uploads/ (154/154 active files verified on disk)                     |
+-----------------------------------------------------------------------+
```

---

## Active vs. Orphaned Flutter Structure

- **Active Navigation (`main.dart`):**
  - `screens/auth_screen.dart`: Sign In / Register / Guest (`X-Guest-Session-ID`) / Server URL config. *(JWT is currently held only in RAM, not persisted across restarts.)*
  - `screens/main_shell.dart`: 4-tab `IndexedStack` (`DashboardTab`, `SearchTab`, `VaultTab`, `SettingsTab`).
  - `screens/camera_scan_screen.dart`: Triggers OS `ImagePicker` (`POST /upload`), currently affected by nested `res['document']['image_url']` parsing bug.
  - `screens/gallery_import_screen.dart`: Multi-file picker (`async_processing=true`); decorative `Recent | Albums` toggle.
  - `screens/sync_folder_screen.dart`: Real `PhotoManager` / SAF / multi-file incremental sync + `/sync/status` polling.
  - `screens/document_detail_screen.dart`: Image viewer + OCR text copy + highlight painter (entities computed but unrendered; lacks delete/PDF/relationships/tamper controls).
- **Orphaned Legacy Files (`0` active callers):**
  - `screens/home_screen.dart` (`4,262` lines) and `screens/search_screen.dart` (`91` lines).

---

## API Overview & Security Status

All protected data endpoints (`/upload`, `/images*`, `/uploads/{filename}`, `/search*`, `/analyze-tampering/*`, `/patentable/*`, `/person/*`) enforce tenant ownership or `X-Guest-Session-ID` isolation via Phase 1 middleware; unauthenticated callers resolve to `id = -1` (empty vault or `401`/`403`).

| Category | Key Endpoints | Auth |
|---|---|---|
| Auth | `POST /auth/register`, `POST /auth/login`, `GET /auth/me`, `GET /auth/users` (admin only), `GET /admin/stats` (admin only) | Public / Bearer / Admin |
| Documents | `POST /upload`, `GET /images`, `GET /images/{id}`, `DELETE /images/{id}`, `GET /images/{id}/file`, `GET /images/{id}/thumbnail`, `GET /uploads/{filename}` | Auth / Guest |
| Sync & Links | `POST /images/sync-check`, `GET /sync/status`, `GET /images/sync-status`, `GET /images/{id}/relationships` | Auth / Guest |
| Search | `POST /search`, `GET /search`, `POST /search/semantic`, `POST /search/visual_region`, `POST /search/person`, `POST /person/re-identify` | Auth / Guest |
| Export & Forensics | `GET /images/{id}/export-pdf`, `POST /images/export-multi-pdf`, `GET /analyze-tampering/{id}`, `GET /patentable/forgery-localizer/{id}`, `POST /patentable/stego-crypto-bind/{id}` | Auth / Guest |
| System & Research | `GET /health`, `GET /api/health`, `/qa`, `/documents/clusters`, `/expert/diagnose`, `/search/instruction`, `/educational/semantic-search`, `/search/geo`, `/search/change-aware`, `/search/feedback`, `/zk/*` | Mixed / Auth |

---

## Local Setup & Testing

### Isolated Android Wi-Fi Demo (Windows)

This mode runs a separate backend on port `8001` with data under
`%LOCALAPPDATA%\DocuLensDemo\data`. It skips `backend/.env`, uses per-run demo
secrets, and disables model downloads and external AI API credentials. The
normal app build and EC2 URL remain unchanged.

1. Start the demo backend from the project root:

   ```powershell
   python backend\run_demo.py
   ```

   Stop it with `Ctrl+C`. Demo data is preserved under the isolated data root.
2. From `mobile_app`, build the side-by-side demo APK:

   ```powershell
   flutter build apk --debug `
     --dart-define=DOCULENS_DEMO_BUILD=true `
     --dart-define=DOCULENS_DEMO_API_URL=http://192.168.1.5:8001
   ```
3. Install `build\app\outputs\flutter-apk\app-debug.apk` after connecting the
   phone over wireless ADB. The demo app uses a separate `.demo` package ID.

The backend listens only on the current Wi-Fi address `192.168.1.5`; no
Windows Firewall rule is created automatically. If phone connectivity is
blocked, stop and request approval before changing firewall settings.

### Backend
```bash
cd AI_Image_Search/backend
python -m venv venv
venv\Scripts\activate  # Windows
pip install torch torchvision --index-url https://download.pytorch.org/whl/cpu
pip install -r requirements-prod.txt
# Also install runtime deps missing from requirements-prod.txt:
pip install faiss-cpu PyWavelets cryptography scipy
uvicorn app.main:app --host 0.0.0.0 --port 8000 --workers 1
```
**Note for local JWT stability:** Set `SECRET_KEY=<random-64-char-hex>` in `backend/.env` so `uvicorn` restarts do not regenerate ephemeral keys.

### Verification Commands
```bash
# Backend pytest suite (149 tests; 147 passed, 2 known dataset/tie failures in test_e2e_regression.py)
cd AI_Image_Search/backend
pytest tests/ -v

# Flutter analyzer & test suite (4 passed, 1 failing stale smoke assertion in widget_test.dart)
cd ../mobile_app
flutter pub get
flutter analyze
flutter test
```
