"""Semantic Search Engine using Sentence Transformers, FAISS MIPS Vector Indexing, and Cosine Similarity."""

import os
import sys

os.environ["USE_TF"] = "0"
os.environ["USE_TORCH"] = "1"
os.environ["TRANSFORMERS_NO_TF"] = "1"
os.environ["HF_HUB_DISABLE_SYMLINKS_WARNING"] = "1"
sys.modules["tensorflow"] = None

import pickle
import re
from pathlib import Path
from typing import Any, Optional
import threading
import tempfile

import numpy as np
from sentence_transformers import SentenceTransformer, util

try:
    import faiss
    FAISS_AVAILABLE = True
except ImportError:
    faiss = None
    FAISS_AVAILABLE = False

from app.database import list_images

ROOT_DIR = Path(os.getenv("DOCULENS_ROOT", str(Path(__file__).resolve().parents[2])))
EMBEDDINGS_FILE = ROOT_DIR / "database" / "embeddings.pkl"
FAISS_INDEX_FILE = ROOT_DIR / "database" / "semantic_faiss.index"
EMBEDDING_DIM = 384

_model: SentenceTransformer | None = None
_faiss_index: Any = None
_faiss_lock = threading.RLock()
_IN_MEMORY_CACHE = {"embeddings": None, "metadata": None}
_embedding_lock = threading.RLock()


def _clean_semantic_field(value: Any) -> str:
    """Normalizes OCR/text fields and strips placeholder strings before embedding."""
    if not value:
        return ""
    text = str(value).strip()
    if not text or text.lower() in {"(no text detected)", "no text detected", "(empty)"}:
        return ""
    return re.sub(r"\s+", " ", text).strip()


def _has_meaningful_text(text: str) -> bool:
    """Rejects tiny OCR symbol garbage (e.g. '0 0 =ळ') from polluting document embeddings."""
    if not text:
        return False
    tokens = re.findall(r"[a-zA-Z0-9\u0900-\u097F]{2,}", text)
    letters = re.findall(r"[a-zA-Z\u0900-\u097F]", text)
    return len(tokens) >= 1 and len(letters) >= 3


def is_gibberish_token(token: str) -> bool:
    """Detects random keyboard/gibberish ASCII tokens without blocking valid IDs, acronyms, or Indic words."""
    tok = token.strip().lower()
    if len(tok) < 5 or not tok.isascii() or not tok.isalpha():
        return False
    # 4+ identical letters in a row (e.g., "zzzzz")
    if re.search(r"([a-z])\1{3,}", tok):
        return True
    if len(tok) >= 7:
        # 6+ consecutive consonants (using 'y' as vowel) or < 16% vowel ratio
        if re.search(r"[^aeiouy]{6,}", tok):
            return True
        vowels = sum(1 for ch in tok if ch in "aeiouy")
        if (vowels / len(tok)) < 0.16:
            return True
    return False


def has_ungrounded_gibberish(query: str, corpus_rows: Optional[list[dict]] = None) -> bool:
    """Returns True if the query contains clear gibberish tokens absent from user documents."""
    q_clean = (query or "").strip()
    if not q_clean:
        return False
    tokens = re.findall(r"[a-zA-Z0-9\u0900-\u097F]+", q_clean.lower())
    gib_tokens = [t for t in tokens if is_gibberish_token(t)]
    if not gib_tokens:
        return False

    if corpus_rows is not None:
        haystack = " ".join(
            f"{r.get('image_name', '')} {r.get('extracted_text', '')} {r.get('cleaned_text', '')} {r.get('blip_caption', '')} {r.get('qr_payload', '')}".lower()
            for r in corpus_rows
        )
        # If the weird token literally appears in any document, do NOT treat it as gibberish
        if all(gt in haystack for gt in gib_tokens):
            return False
    return True


def _build_semantic_document_text(doc_row: dict) -> str:
    """Builds cleaned, bilingual-searchable text for MiniLM embedding without placeholder/noise pollution."""
    cleaned = _clean_semantic_field(doc_row.get("cleaned_text"))
    raw_ocr = _clean_semantic_field(doc_row.get("extracted_text"))
    primary_ocr = cleaned or raw_ocr
    if primary_ocr and not _has_meaningful_text(primary_ocr):
        primary_ocr = ""
    qr_info = _clean_semantic_field(doc_row.get("qr_payload"))
    stego_info = _clean_semantic_field(doc_row.get("stego_payload"))
    blip_info = _clean_semantic_field(doc_row.get("blip_caption"))

    parts = [p for p in (primary_ocr, qr_info, stego_info, blip_info) if p]
    if not parts:
        return ""

    text = re.sub(r"\s+", " ", " ".join(parts)).strip()
    from app.translation import is_devanagari, translate_indic_text
    if is_devanagari(text):
        tr = translate_indic_text(text)
        text = tr.get("searchable_translated_text", text)
    return text


def _normalize_float32_vectors(emb: Any) -> np.ndarray:
    """Converts embeddings to finite float32 (N, 384) and validates non-zero norm."""
    arr = emb.detach().cpu().numpy().astype(np.float32) if hasattr(emb, "detach") else np.asarray(emb, dtype=np.float32)
    if arr.ndim == 1:
        arr = arr.reshape(1, -1)
    if arr.ndim != 2 or arr.shape[1] != EMBEDDING_DIM:
        raise ValueError(f"Expected 2D embeddings of dim {EMBEDDING_DIM}, got shape {arr.shape}")
    if not np.all(np.isfinite(arr)):
        raise ValueError("Semantic embedding contains NaN or Inf values.")
    norms = np.linalg.norm(arr, axis=1, keepdims=True)
    if np.any(norms <= 1e-12):
        raise ValueError("Semantic embedding has zero L2 norm.")
    return np.ascontiguousarray(arr / norms, dtype=np.float32)


def _atomic_write_pickle(payload: dict) -> None:
    EMBEDDINGS_FILE.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".emb_", suffix=".tmp", dir=str(EMBEDDINGS_FILE.parent))
    try:
        with os.fdopen(fd, "wb") as f:
            pickle.dump(payload, f)
        os.replace(tmp_path, EMBEDDINGS_FILE)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def _atomic_write_faiss(idx: Any) -> None:
    FAISS_INDEX_FILE.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".faiss_", suffix=".tmp", dir=str(FAISS_INDEX_FILE.parent))
    os.close(fd)
    try:
        faiss.write_index(idx, str(tmp_path))
        os.replace(tmp_path, FAISS_INDEX_FILE)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def get_embedding_model() -> SentenceTransformer:
    """
    Lazy-load the SentenceTransformer model singleton with local cache snapshot support.
    When USE_MULTILINGUAL_EMBEDDINGS=true, loads paraphrase-multilingual-MiniLM-L12-v2
    (384-dim) instead of all-MiniLM-L6-v2.
    Note: switching models requires rebuilding the FAISS index (semantic_faiss.index / embeddings.pkl).
    """
    global _model
    if _model is None:
        use_multi = os.getenv("USE_MULTILINGUAL_EMBEDDINGS", "false").strip().lower() in (
            "1", "true", "yes", "on"
        )
        model_id = (
            "paraphrase-multilingual-MiniLM-L12-v2"
            if use_multi
            else "all-MiniLM-L6-v2"
        )
        if not use_multi:
            snapshots = list(Path.home().glob(".cache/huggingface/hub/models--sentence-transformers--all-MiniLM-L6-v2/snapshots/*"))
            if snapshots:
                try:
                    _model = SentenceTransformer(str(snapshots[0]))
                    return _model
                except Exception:
                    pass

        try:
            _model = SentenceTransformer(model_id, local_files_only=True)
        except Exception:
            _model = SentenceTransformer(model_id)
    return _model


def get_faiss_index(expected_count: Optional[int] = None) -> Any:
    """Retrieves or loads the persistent FAISS IndexFlatIP(384) vector index, auto-healing mismatches."""
    global _faiss_index
    if not FAISS_AVAILABLE:
        return None

    with _faiss_lock:
        if _faiss_index is not None:
            valid_dim = getattr(_faiss_index, "d", EMBEDDING_DIM) == EMBEDDING_DIM
            valid_count = expected_count is None or _faiss_index.ntotal == expected_count
            if valid_dim and valid_count:
                return _faiss_index
            _faiss_index = None

        if FAISS_INDEX_FILE.exists():
            try:
                loaded_idx = faiss.read_index(str(FAISS_INDEX_FILE))
                valid_dim = getattr(loaded_idx, "d", -1) == EMBEDDING_DIM
                valid_count = expected_count is None or loaded_idx.ntotal == expected_count
                if valid_dim and valid_count:
                    _faiss_index = loaded_idx
                    return _faiss_index
                print(
                    f"[FAISS Index Mismatch] Expected dim={EMBEDDING_DIM} count={expected_count}, "
                    f"got dim={getattr(loaded_idx, 'd', None)} count={loaded_idx.ntotal}; rebuilding."
                )
            except Exception as e:
                print(f"[FAISS Load Warning] {e}; rebuilding.")

        # Missing, corrupt, or count-mismatched index: rebuild from stored embeddings
        index_data = load_embeddings_index()
        if index_data and index_data[0] is not None:
            doc_embeddings, meta = index_data
            if len(meta) == 0:
                idx = faiss.IndexFlatIP(EMBEDDING_DIM)
                try:
                    _atomic_write_faiss(idx)
                except Exception:
                    pass
                _faiss_index = idx
                return _faiss_index
            try:
                emb_np = _normalize_float32_vectors(doc_embeddings)
                idx = faiss.IndexFlatIP(EMBEDDING_DIM)
                idx.add(emb_np)
                try:
                    _atomic_write_faiss(idx)
                except Exception:
                    pass
                _faiss_index = idx
                return _faiss_index
            except Exception as e:
                print(f"[FAISS Rebuild Warning] {e}")
    return None


def build_embeddings_index() -> int:
    """
    Generate and save embeddings for all clean completed documents in SQLite,
    building both the pickle vector cache and FAISS IndexFlatIP(384) index.
    Returns the number of indexed documents.
    """
    global _faiss_index
    images = [
        img for img in list_images(include_quarantined=False)
        if not img.get("indexing_status") or img.get("indexing_status") == "completed"
    ]

    texts = []
    metadata = []
    for img in images:
        text = _build_semantic_document_text(img)
        if not text:
            continue
        texts.append(text)
        metadata.append(img)

    if not texts:
        empty_np = np.empty((0, EMBEDDING_DIM), dtype=np.float32)
        with _embedding_lock:
            _atomic_write_pickle({"embeddings": empty_np, "metadata": []})
            _IN_MEMORY_CACHE["embeddings"] = empty_np
            _IN_MEMORY_CACHE["metadata"] = []
        if FAISS_AVAILABLE:
            with _faiss_lock:
                idx = faiss.IndexFlatIP(EMBEDDING_DIM)
                _atomic_write_faiss(idx)
                _faiss_index = idx
        return 0

    model = get_embedding_model()
    embeddings = model.encode(texts, convert_to_tensor=True, show_progress_bar=False)
    emb_np = _normalize_float32_vectors(embeddings)

    with _embedding_lock:
        _atomic_write_pickle({"embeddings": emb_np, "metadata": metadata})
        _IN_MEMORY_CACHE["embeddings"] = emb_np
        _IN_MEMORY_CACHE["metadata"] = metadata

    if FAISS_AVAILABLE:
        idx = faiss.IndexFlatIP(EMBEDDING_DIM)
        idx.add(emb_np)
        with _faiss_lock:
            _faiss_index = idx
            try:
                _atomic_write_faiss(idx)
            except Exception as e:
                print(f"[FAISS Write Warning] {e}")

    return len(texts)


def append_single_embedding(doc_row: dict) -> None:
    """Incrementally upsert a single document embedding to memory, disk, and FAISS."""
    global _IN_MEMORY_CACHE, _faiss_index
    doc_id = doc_row.get("id")
    if doc_row.get("is_quarantined", 0) == 1:
        if doc_id is not None:
            remove_single_embedding(doc_id)
        return
    if doc_row.get("indexing_status") and doc_row.get("indexing_status") != "completed":
        return

    text = _build_semantic_document_text(doc_row)
    if not text:
        if doc_id is not None:
            remove_single_embedding(doc_id)
        return

    model = get_embedding_model()
    new_emb = model.encode([text], convert_to_tensor=True)
    new_np = _normalize_float32_vectors(new_emb)

    if not EMBEDDINGS_FILE.exists():
        build_embeddings_index()
        return

    with _embedding_lock:
        try:
            if _IN_MEMORY_CACHE["embeddings"] is None:
                with open(EMBEDDINGS_FILE, "rb") as f:
                    data = pickle.load(f)
                old_embeddings = _normalize_float32_vectors(data.get("embeddings")) if len(data.get("metadata", [])) > 0 else np.empty((0, EMBEDDING_DIM), dtype=np.float32)
                old_metadata = list(data.get("metadata", []))
            else:
                old_metadata = list(_IN_MEMORY_CACHE["metadata"] or [])
                old_embeddings = _normalize_float32_vectors(_IN_MEMORY_CACHE["embeddings"]) if len(old_metadata) > 0 else np.empty((0, EMBEDDING_DIM), dtype=np.float32)

            if len(old_embeddings) != len(old_metadata):
                raise ValueError("Embeddings and metadata lengths diverged.")

            existing_idx = next((i for i, m in enumerate(old_metadata) if m.get("id") == doc_id), None)

            if existing_idx is not None:
                old_metadata[existing_idx] = dict(doc_row)
                updated_embeddings = np.array(old_embeddings, dtype=np.float32, copy=True)
                updated_embeddings[existing_idx] = new_np[0]
                _IN_MEMORY_CACHE["embeddings"] = updated_embeddings
                _IN_MEMORY_CACHE["metadata"] = old_metadata
                _atomic_write_pickle({"embeddings": updated_embeddings, "metadata": old_metadata})
                _rebuild_faiss_from_tensor_locked(updated_embeddings)
                return

            updated_embeddings = np.vstack([old_embeddings, new_np]) if len(old_embeddings) > 0 else new_np
            old_metadata.append(dict(doc_row))
            _IN_MEMORY_CACHE["embeddings"] = updated_embeddings
            _IN_MEMORY_CACHE["metadata"] = old_metadata
            _atomic_write_pickle({"embeddings": updated_embeddings, "metadata": old_metadata})

            if FAISS_AVAILABLE:
                with _faiss_lock:
                    idx = get_faiss_index(expected_count=len(old_metadata) - 1)
                    if idx is not None and idx.ntotal == len(old_metadata) - 1:
                        idx.add(new_np)
                        _atomic_write_faiss(idx)
                    else:
                        _rebuild_faiss_from_tensor_unlocked(updated_embeddings)
        except Exception as e:
            print(f"[Semantic Index Incremental Warning] {e}; rebuilding full index.")
            build_embeddings_index()


def _rebuild_faiss_from_tensor_unlocked(embeddings: Any) -> None:
    global _faiss_index
    if not FAISS_AVAILABLE or embeddings is None:
        return
    if len(embeddings) == 0:
        idx = faiss.IndexFlatIP(EMBEDDING_DIM)
        _atomic_write_faiss(idx)
        _faiss_index = idx
        return
    emb_np = _normalize_float32_vectors(embeddings)
    idx = faiss.IndexFlatIP(EMBEDDING_DIM)
    idx.add(emb_np)
    _atomic_write_faiss(idx)
    _faiss_index = idx


def _rebuild_faiss_from_tensor_locked(embeddings: Any) -> None:
    with _faiss_lock:
        _rebuild_faiss_from_tensor_unlocked(embeddings)


def remove_single_embedding(image_id: int) -> bool:
    """Removes deleted document vector and metadata from RAM, pickle, and FAISS index."""
    global _IN_MEMORY_CACHE, _faiss_index
    if not EMBEDDINGS_FILE.exists() and _IN_MEMORY_CACHE["embeddings"] is None:
        return False

    with _embedding_lock:
        try:
            if _IN_MEMORY_CACHE["embeddings"] is None:
                with open(EMBEDDINGS_FILE, "rb") as f:
                    data = pickle.load(f)
                old_metadata = list(data.get("metadata", []))
                old_embeddings = _normalize_float32_vectors(data.get("embeddings")) if len(old_metadata) > 0 else np.empty((0, EMBEDDING_DIM), dtype=np.float32)
            else:
                old_metadata = list(_IN_MEMORY_CACHE["metadata"] or [])
                old_embeddings = _normalize_float32_vectors(_IN_MEMORY_CACHE["embeddings"]) if len(old_metadata) > 0 else np.empty((0, EMBEDDING_DIM), dtype=np.float32)

            keep_indices = [i for i, m in enumerate(old_metadata) if m.get("id") != image_id]
            if len(keep_indices) == len(old_metadata):
                return False

            new_metadata = [old_metadata[i] for i in keep_indices]
            if len(keep_indices) == 0:
                new_embeddings = np.empty((0, EMBEDDING_DIM), dtype=np.float32)
            else:
                new_embeddings = np.ascontiguousarray(old_embeddings[keep_indices], dtype=np.float32)

            _IN_MEMORY_CACHE["embeddings"] = new_embeddings
            _IN_MEMORY_CACHE["metadata"] = new_metadata
            _atomic_write_pickle({"embeddings": new_embeddings, "metadata": new_metadata})
            _rebuild_faiss_from_tensor_locked(new_embeddings)
            return True
        except Exception as e:
            print(f"[Semantic Index Remove Warning] {e}; falling back to full rebuild.")
            build_embeddings_index()
            return True


def load_embeddings_index() -> tuple[Any, list[dict]] | None:
    """Load cached embeddings and document metadata, auto-rebuilding from SQLite if corrupted."""
    global _IN_MEMORY_CACHE, _faiss_index
    with _embedding_lock:
        if _IN_MEMORY_CACHE["embeddings"] is not None and _IN_MEMORY_CACHE["metadata"] is not None:
            return _IN_MEMORY_CACHE["embeddings"], _IN_MEMORY_CACHE["metadata"]

        if not EMBEDDINGS_FILE.exists():
            build_embeddings_index()

        if not EMBEDDINGS_FILE.exists():
            return None

        try:
            with open(EMBEDDINGS_FILE, "rb") as f:
                data = pickle.load(f)
            if not isinstance(data, dict) or "embeddings" not in data or "metadata" not in data:
                raise ValueError("Invalid embeddings pickle payload structure.")
            meta = list(data["metadata"])
            if len(meta) == 0:
                emb_np = np.empty((0, EMBEDDING_DIM), dtype=np.float32)
            else:
                emb_np = _normalize_float32_vectors(data["embeddings"])
                if emb_np.shape[0] != len(meta):
                    raise ValueError(f"Vector/metadata count mismatch: {emb_np.shape[0]} vs {len(meta)}")
            _IN_MEMORY_CACHE["embeddings"] = emb_np
            _IN_MEMORY_CACHE["metadata"] = meta
            return emb_np, meta
        except Exception as e:
            print(f"[Semantic Cache Recovery] Rebuilding corrupted embeddings store ({e}).")
            _IN_MEMORY_CACHE["embeddings"] = None
            _IN_MEMORY_CACHE["metadata"] = None
            with _faiss_lock:
                _faiss_index = None
            try:
                EMBEDDINGS_FILE.unlink(missing_ok=True)
            except OSError:
                pass
            try:
                FAISS_INDEX_FILE.unlink(missing_ok=True)
            except OSError:
                pass
            build_embeddings_index()
            if _IN_MEMORY_CACHE["embeddings"] is not None:
                return _IN_MEMORY_CACHE["embeddings"], _IN_MEMORY_CACHE["metadata"]
            return None


DEFAULT_SIMILARITY_THRESHOLD = 0.29


def encode_semantic_query(query: str) -> tuple[str, np.ndarray]:
    """Encodes and L2-normalizes a semantic query once (expanding bilingual synonyms if applicable)."""
    model = get_embedding_model()
    from app.translation import get_query_expansions
    expanded_terms = get_query_expansions(query)
    search_query_text = " ".join(expanded_terms[:3]) if len(expanded_terms) > 1 else query
    query_emb = model.encode(search_query_text, convert_to_numpy=True)
    q_np = _normalize_float32_vectors(query_emb)
    return search_query_text, q_np


def semantic_search(
    query: str,
    top_k: int = 10,
    min_score: Optional[float] = None,
    user_id: Optional[int] = None,
    query_embedding: Optional[np.ndarray] = None,
) -> list[dict]:
    """
    Perform semantic vector search using FAISS MIPS IndexFlatIP (or NumPy Cosine BLAS fallback)
    and Adaptive Dynamic Thresholding, strictly pre-filtered by tenant user_id when provided.
    """
    q_clean = (query or "").strip()
    if not q_clean:
        return []
    is_num_q = bool(re.match(r"^[\d\s,.-]+$", q_clean))

    index_data = load_embeddings_index()
    if not index_data:
        return []

    doc_embeddings, metadata = index_data
    if len(metadata) == 0:
        return []

    eligible_indices = [
        idx for idx, m in enumerate(metadata)
        if (user_id is None or m.get("user_id") == user_id)
        and (not m.get("indexing_status") or m.get("indexing_status") == "completed")
        and m.get("is_quarantined", 0) == 0
    ]
    if not eligible_indices:
        return []

    scoped_meta = [metadata[idx] for idx in eligible_indices]
    if has_ungrounded_gibberish(q_clean, scoped_meta):
        return []

    if query_embedding is not None:
        q_np = _normalize_float32_vectors(query_embedding)
    else:
        _, q_np = encode_semantic_query(query)

    faiss_idx = get_faiss_index(expected_count=len(metadata))
    scores_arr = None

    if faiss_idx is not None and faiss_idx.ntotal == len(metadata):
        try:
            D, I = faiss_idx.search(q_np, len(metadata))
            scores_arr = np.zeros(len(metadata), dtype=np.float32)
            valid_mask = (I[0] >= 0) & (I[0] < len(metadata))
            scores_arr[I[0][valid_mask]] = D[0][valid_mask]
        except Exception:
            scores_arr = None

    # Fallback to NumPy dot-product cosine similarity if FAISS is unavailable
    if scores_arr is None:
        emb_np = _normalize_float32_vectors(doc_embeddings)
        scores_arr = np.dot(emb_np, q_np[0]).astype(np.float32)

    raw_scores = [round(float(s), 4) for s in scores_arr]

    scoped_raw_scores = [raw_scores[idx] for idx in eligible_indices]

    # Calibrate threshold so natural-language paraphrase queries maintain strong recall while blocking noise
    if min_score is None:
        from app.scoring.custom_scorer import get_custom_scorer
        scorer = get_custom_scorer()
        dynamic_tau = scorer.compute_adaptive_threshold(query, scoped_raw_scores)
        if is_num_q:
            min_tau_bound = 0.42
        elif len(q_clean.split()) == 1:
            min_tau_bound = 0.33
        else:
            min_tau_bound = DEFAULT_SIMILARITY_THRESHOLD
        calibrated_threshold = max(min_tau_bound, min(0.72, dynamic_tau))
    else:
        calibrated_threshold = min_score

    results = []
    debug_search = os.getenv("DEBUG_SEARCH", "0") == "1"

    for idx in eligible_indices:
        score_val = raw_scores[idx]
        doc_info = dict(metadata[idx])
        img_name = doc_info.get("image_name") or Path(doc_info.get("image_path", "")).name
        raw_t = (doc_info.get("extracted_text", "") + " " + doc_info.get("cleaned_text", "")).lower()

        q_nums = re.findall(r"\d+", q_clean)
        has_num_match = any(num in raw_t or num in img_name.lower() for num in q_nums) if q_nums else False
        if is_num_q and not has_num_match and score_val < 0.52:
            if debug_search:
                print(f"  -> REJECT (Numeric Guard): {img_name:<28} | Score: {score_val:.4f} < 0.5200 and query digits not in OCR text")
            continue

        if score_val >= calibrated_threshold:
            doc_info["similarity_score"] = score_val
            results.append(doc_info)
            if debug_search:
                print(f"  -> ACCEPT: {img_name:<28} | Score: {score_val:.4f} >= {calibrated_threshold:.4f}")
        else:
            if debug_search and score_val > 0.15:
                print(f"  -> REJECT: {img_name:<28} | Score: {score_val:.4f} < {calibrated_threshold:.4f}")

    results.sort(key=lambda x: x["similarity_score"], reverse=True)
    if debug_search:
        print(f"[Semantic Search] Total eligible matches passing adaptive threshold: {len(results[:top_k])}\n")
    return results[:top_k]
