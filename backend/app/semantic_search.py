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

_model: SentenceTransformer | None = None
_faiss_index: Any = None
_faiss_lock = threading.RLock()
_IN_MEMORY_CACHE = {"embeddings": None, "metadata": None}
_embedding_lock = threading.RLock()


def get_embedding_model() -> SentenceTransformer:
    """Lazy-load the SentenceTransformer model singleton with local cache snapshot support."""
    global _model
    if _model is None:
        snapshots = list(Path.home().glob(".cache/huggingface/hub/models--sentence-transformers--all-MiniLM-L6-v2/snapshots/*"))
        if snapshots:
            try:
                _model = SentenceTransformer(str(snapshots[0]))
                return _model
            except Exception:
                pass

        try:
            _model = SentenceTransformer("all-MiniLM-L6-v2", local_files_only=True)
        except Exception:
            _model = SentenceTransformer("all-MiniLM-L6-v2")
    return _model


def get_faiss_index() -> Any:
    """Retrieves or loads the persistent FAISS IndexFlatIP(384) vector index."""
    global _faiss_index
    if not FAISS_AVAILABLE:
        return None
    if _faiss_index is not None:
        return _faiss_index

    with _faiss_lock:
        if _faiss_index is not None:
            return _faiss_index
        if FAISS_INDEX_FILE.exists():
            try:
                _faiss_index = faiss.read_index(str(FAISS_INDEX_FILE))
                return _faiss_index
            except Exception as e:
                print(f"[FAISS Load Warning] {e}")

        # If index file does not exist, build from cache/database if available
        index_data = load_embeddings_index()
        if index_data and index_data[0] is not None and len(index_data[1]) > 0:
            doc_embeddings, _ = index_data
            emb_np = doc_embeddings.detach().cpu().numpy().astype(np.float32) if hasattr(doc_embeddings, "detach") else np.array(doc_embeddings, dtype=np.float32)
            if emb_np.ndim == 2 and emb_np.shape[0] > 0:
                faiss.normalize_L2(emb_np)
                idx = faiss.IndexFlatIP(emb_np.shape[1])
                idx.add(emb_np)
                try:
                    FAISS_INDEX_FILE.parent.mkdir(parents=True, exist_ok=True)
                    faiss.write_index(idx, str(FAISS_INDEX_FILE))
                except Exception:
                    pass
                _faiss_index = idx
                return _faiss_index
    return None


def build_embeddings_index() -> int:
    """
    Generate and save embeddings for all images currently in SQLite,
    building both the pickle vector cache and FAISS IndexFlatIP index.
    Returns the number of indexed documents.
    """
    global _faiss_index
    images = list_images(include_quarantined=False)
    if not images:
        images = list_images(include_quarantined=True)
    if not images:
        return 0

    model = get_embedding_model()
    
    texts = []
    metadata = []
    from app.translation import is_devanagari, translate_indic_text
    for img in images:
        raw_ocr = (img.get("cleaned_text") or img.get("extracted_text") or "").strip()
        qr_info = (img.get("qr_payload") or "").strip()
        blip_info = (img.get("blip_caption") or "").strip()
        text = f"{raw_ocr} {qr_info} {blip_info}".strip() or img.get("image_name", "")
        if is_devanagari(text):
            tr = translate_indic_text(text)
            text = tr["searchable_translated_text"]
        texts.append(text)
        metadata.append(img)

    embeddings = model.encode(texts, convert_to_tensor=True, show_progress_bar=False)

    EMBEDDINGS_FILE.parent.mkdir(parents=True, exist_ok=True)
    with open(EMBEDDINGS_FILE, "wb") as f:
        pickle.dump({"embeddings": embeddings, "metadata": metadata}, f)

    with _embedding_lock:
        _IN_MEMORY_CACHE["embeddings"] = embeddings
        _IN_MEMORY_CACHE["metadata"] = metadata

    if FAISS_AVAILABLE:
        emb_np = embeddings.detach().cpu().numpy().astype(np.float32)
        faiss.normalize_L2(emb_np)
        idx = faiss.IndexFlatIP(emb_np.shape[1])
        idx.add(emb_np)
        with _faiss_lock:
            _faiss_index = idx
            try:
                faiss.write_index(idx, str(FAISS_INDEX_FILE))
            except Exception as e:
                print(f"[FAISS Write Warning] {e}")

    return len(texts)


def append_single_embedding(doc_row: dict) -> None:
    """Incrementally upsert a single document embedding to memory, disk, and FAISS."""
    global _IN_MEMORY_CACHE, _faiss_index
    raw_ocr = (doc_row.get("cleaned_text") or doc_row.get("extracted_text") or "").strip()
    qr_info = (doc_row.get("qr_payload") or "").strip()
    blip_info = (doc_row.get("blip_caption") or "").strip()
    text = f"{raw_ocr} {qr_info} {blip_info}".strip() or doc_row.get("image_name", "")
    if not text:
        return
    from app.translation import is_devanagari, translate_indic_text
    if is_devanagari(text):
        tr = translate_indic_text(text)
        text = tr["searchable_translated_text"]
    model = get_embedding_model()
    new_emb = model.encode([text], convert_to_tensor=True)
    doc_id = doc_row.get("id")

    if not EMBEDDINGS_FILE.exists():
        build_embeddings_index()
        return

    with _embedding_lock:
        try:
            if _IN_MEMORY_CACHE["embeddings"] is None:
                with open(EMBEDDINGS_FILE, "rb") as f:
                    data = pickle.load(f)
                old_embeddings = data.get("embeddings")
                old_metadata = list(data.get("metadata", []))
            else:
                old_embeddings = _IN_MEMORY_CACHE["embeddings"]
                old_metadata = list(_IN_MEMORY_CACHE["metadata"])

            import torch
            existing_idx = next((i for i, m in enumerate(old_metadata) if m.get("id") == doc_id), None)

            if existing_idx is not None:
                old_metadata[existing_idx] = dict(doc_row)
                if isinstance(old_embeddings, torch.Tensor):
                    updated_embeddings = old_embeddings.clone()
                    updated_embeddings[existing_idx] = new_emb[0].to(updated_embeddings.device)
                else:
                    updated_embeddings = np.array(old_embeddings, copy=True)
                    updated_embeddings[existing_idx] = new_emb.detach().cpu().numpy()[0]
                _IN_MEMORY_CACHE["embeddings"] = updated_embeddings
                _IN_MEMORY_CACHE["metadata"] = old_metadata
                with open(EMBEDDINGS_FILE, "wb") as f:
                    pickle.dump({"embeddings": updated_embeddings, "metadata": old_metadata}, f)
                _rebuild_faiss_from_tensor_locked(updated_embeddings)
                return

            if isinstance(old_embeddings, torch.Tensor):
                updated_embeddings = torch.cat([old_embeddings, new_emb], dim=0)
            else:
                updated_embeddings = np.vstack([old_embeddings, new_emb.detach().cpu().numpy()])

            old_metadata.append(dict(doc_row))
            _IN_MEMORY_CACHE["embeddings"] = updated_embeddings
            _IN_MEMORY_CACHE["metadata"] = old_metadata

            with open(EMBEDDINGS_FILE, "wb") as f:
                pickle.dump({"embeddings": updated_embeddings, "metadata": old_metadata}, f)

            if FAISS_AVAILABLE:
                with _faiss_lock:
                    idx = get_faiss_index()
                    if idx is not None and idx.ntotal == len(old_metadata) - 1:
                        new_np = new_emb.detach().cpu().numpy().astype(np.float32)
                        faiss.normalize_L2(new_np)
                        idx.add(new_np)
                        faiss.write_index(idx, str(FAISS_INDEX_FILE))
                    else:
                        _rebuild_faiss_from_tensor_unlocked(updated_embeddings)
        except Exception as e:
            print(f"[Semantic Index Incremental Warning] {e}; rebuilding full index.")
            build_embeddings_index()


def _rebuild_faiss_from_tensor_unlocked(embeddings: Any) -> None:
    global _faiss_index
    if not FAISS_AVAILABLE or embeddings is None or len(embeddings) == 0:
        return
    emb_np = embeddings.detach().cpu().numpy().astype(np.float32) if hasattr(embeddings, "detach") else np.array(embeddings, dtype=np.float32)
    if emb_np.ndim == 2 and emb_np.shape[0] > 0:
        faiss.normalize_L2(emb_np)
        idx = faiss.IndexFlatIP(emb_np.shape[1])
        idx.add(emb_np)
        FAISS_INDEX_FILE.parent.mkdir(parents=True, exist_ok=True)
        faiss.write_index(idx, str(FAISS_INDEX_FILE))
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
                old_embeddings = data.get("embeddings")
                old_metadata = list(data.get("metadata", []))
            else:
                old_embeddings = _IN_MEMORY_CACHE["embeddings"]
                old_metadata = list(_IN_MEMORY_CACHE["metadata"])

            keep_indices = [i for i, m in enumerate(old_metadata) if m.get("id") != image_id]
            if len(keep_indices) == len(old_metadata):
                return False

            new_metadata = [old_metadata[i] for i in keep_indices]
            import torch
            if len(keep_indices) == 0:
                if isinstance(old_embeddings, torch.Tensor):
                    new_embeddings = old_embeddings[:0]
                else:
                    new_embeddings = np.empty((0, 384), dtype=np.float32)
                _IN_MEMORY_CACHE["embeddings"] = new_embeddings
                _IN_MEMORY_CACHE["metadata"] = []
                with open(EMBEDDINGS_FILE, "wb") as f:
                    pickle.dump({"embeddings": new_embeddings, "metadata": []}, f)
                with _faiss_lock:
                    if FAISS_AVAILABLE:
                        idx = faiss.IndexFlatIP(384)
                        FAISS_INDEX_FILE.parent.mkdir(parents=True, exist_ok=True)
                        faiss.write_index(idx, str(FAISS_INDEX_FILE))
                        _faiss_index = idx
                    else:
                        _faiss_index = None
                return True

            if isinstance(old_embeddings, torch.Tensor):
                idx_tensor = torch.tensor(keep_indices, dtype=torch.long, device=old_embeddings.device)
                new_embeddings = old_embeddings.index_select(0, idx_tensor)
            else:
                new_embeddings = np.asarray(old_embeddings)[keep_indices]

            _IN_MEMORY_CACHE["embeddings"] = new_embeddings
            _IN_MEMORY_CACHE["metadata"] = new_metadata
            with open(EMBEDDINGS_FILE, "wb") as f:
                pickle.dump({"embeddings": new_embeddings, "metadata": new_metadata}, f)

            _rebuild_faiss_from_tensor_locked(new_embeddings)
            return True
        except Exception as e:
            print(f"[Semantic Index Remove Warning] {e}; falling back to full rebuild.")
            build_embeddings_index()
            return True


def load_embeddings_index() -> tuple[Any, list[dict]] | None:
    """Load cached embeddings and document metadata with zero-copy in-memory caching."""
    global _IN_MEMORY_CACHE
    if _IN_MEMORY_CACHE["embeddings"] is not None:
        return _IN_MEMORY_CACHE["embeddings"], _IN_MEMORY_CACHE["metadata"]

    if not EMBEDDINGS_FILE.exists():
        build_embeddings_index()

    if not EMBEDDINGS_FILE.exists():
        return None

    try:
        with open(EMBEDDINGS_FILE, "rb") as f:
            data = pickle.load(f)
        _IN_MEMORY_CACHE["embeddings"] = data["embeddings"]
        _IN_MEMORY_CACHE["metadata"] = data["metadata"]
        return _IN_MEMORY_CACHE["embeddings"], _IN_MEMORY_CACHE["metadata"]
    except Exception:
        return None


DEFAULT_SIMILARITY_THRESHOLD = 0.44


def semantic_search(
    query: str,
    top_k: int = 10,
    min_score: Optional[float] = None,
    user_id: Optional[int] = None,
) -> list[dict]:
    """
    Perform semantic vector search using FAISS MIPS IndexFlatIP (or Cosine BLAS fallback)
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

    model = get_embedding_model()
    from app.translation import get_query_expansions
    expanded_terms = get_query_expansions(query)
    search_query_text = " ".join(expanded_terms[:3]) if len(expanded_terms) > 1 else query
    query_emb = model.encode(search_query_text, convert_to_tensor=True)

    faiss_idx = get_faiss_index()
    scores_arr = None

    if faiss_idx is not None and faiss_idx.ntotal == len(metadata):
        try:
            q_np = query_emb.detach().cpu().numpy().astype(np.float32)
            if q_np.ndim == 1:
                q_np = q_np.reshape(1, -1)
            faiss.normalize_L2(q_np)
            # Full candidate MIPS search using FAISS
            D, I = faiss_idx.search(q_np, len(metadata))
            scores_arr = np.zeros(len(metadata), dtype=np.float32)
            scores_arr[I[0]] = D[0]
        except Exception:
            scores_arr = None

    # Fallback to PyTorch/NumPy BLAS cosine similarity if FAISS was bypassed
    if scores_arr is None:
        cos_scores = util.cos_sim(query_emb, doc_embeddings)[0]
        scores_arr = cos_scores.detach().cpu().numpy()

    raw_scores = [round(float(s), 4) for s in scores_arr]

    eligible_indices = [
        idx for idx, m in enumerate(metadata)
        if (user_id is None or m.get("user_id") == user_id)
        and (not m.get("indexing_status") or m.get("indexing_status") == "completed")
        and m.get("is_quarantined", 0) == 0
    ]
    if not eligible_indices:
        return []

    scoped_raw_scores = [raw_scores[idx] for idx in eligible_indices]

    # Calculate Adaptive Dynamic Threshold if min_score is not explicitly provided
    if min_score is None:
        from app.scoring.custom_scorer import get_custom_scorer
        scorer = get_custom_scorer()
        dynamic_tau = scorer.compute_adaptive_threshold(query, scoped_raw_scores)
        if is_num_q:
            min_tau_bound = 0.44
        elif len(q_clean.split()) == 1 and len(q_clean) <= 6:
            min_tau_bound = 0.42
        else:
            min_tau_bound = 0.40
        calibrated_threshold = max(min_tau_bound, min(0.75, dynamic_tau))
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
