"""
Asynchronous Priority-Aware Sync Worker & Multi-Threaded Processing Queue.

Decouples network photo uploading from heavy CPU/GPU AI processing (OCR, NER, QR, CLIP, BLIP).
Features:
- Document & Temporal Priority: Prioritizes important documents (PAN card, Aadhaar, receipts,
  college forms, certificates) and recent photos so users can search newly added documents in seconds
  without waiting for thousands of gallery photos to finish.
- Controlled Safe Parallelism: Runs a 2-worker execution pool preventing laptop CPU/RAM overload
  while doubling background ingestion throughput.
- Immediate Searchability: As soon as an image's OCR and semantic embeddings finish, it is
  immediately committed to SQLite, appended to in-memory embeddings, and cache-invalidated
  so live queries find it right away.
"""

import itertools
import os
import queue
import re
import threading
import time
import traceback
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Any, Optional, List

from app import database
from app.duplicates.detector import check_duplicate
from app.ocr.ocr_engine import extract_text_adaptive
from app.entities import extract_entities, extract_urls
from app.search import extract_image_metadata
from app.visual_detector import get_visual_detector
from app.qr_decoder import extract_qr_payloads
from app.steganography import extract_stego_text, compute_document_hash
from app.captioning import generate_caption
from app.visual_search import get_visual_search_engine
from app.semantic_search import append_single_embedding


PRIORITY_DOCUMENT_KEYWORDS = {
    "pan", "aadhaar", "aadhar", "receipt", "invoice", "bill", "cert", "certificate",
    "marksheet", "id", "card", "college", "exam", "admit", "admission", "fees",
    "fee", "salary", "form", "pass", "bonafide", "hallticket", "hall_ticket",
    "transcript", "degree", "diploma", "ration", "voter", "driving", "license",
    "passport", "challan", "bank", "statement", "document", "doc", "tuition",
    "screenshot", "screen", "scan", "cam"
}


@dataclass
class SyncJob:
    image_id: int
    dest_path: Path
    safe_name: str
    user_id: int
    priority: int = 1


class SyncWorkerManager:
    def __init__(self, num_workers: int = 2):
        self._queue: queue.PriorityQueue = queue.PriorityQueue()
        self._seq = itertools.count()
        self._lock = threading.Lock()
        self._num_workers = num_workers
        self._workers: List[threading.Thread] = []

        self._total_submitted: int = 0
        self._total_completed: int = 0
        self._total_failed: int = 0
        self._active_jobs: Dict[int, str] = {}  # image_id -> safe_name
        self._stage2_queue: queue.Queue = queue.Queue()
        self._stage2_thread: Optional[threading.Thread] = None
        self._ensure_workers_started()

    def _ensure_stage2_worker_started(self):
        if self._stage2_thread is None or not self._stage2_thread.is_alive():
            self._stage2_thread = threading.Thread(
                target=self._stage2_loop,
                name="DocuLens-Stage2Worker",
                daemon=True,
            )
            self._stage2_thread.start()

    def _stage2_loop(self):
        while True:
            task = self._stage2_queue.get()
            try:
                fn, args = task
                fn(*args)
            except Exception as exc:
                print(f"[SyncWorker Stage2 Loop Error] {exc}")
            finally:
                self._stage2_queue.task_done()

    def recover_pending_jobs(self) -> int:
        """Re-enqueues any images left in 'queued' or 'indexing' state after a server restart."""
        recovered = 0
        try:
            with database._connect() as conn:
                rows = conn.execute(
                    """
                    SELECT id, image_path, image_name, user_id
                    FROM images
                    WHERE indexing_status IN ('queued', 'indexing')
                       OR extracted_text = '(indexing in background...)'
                    ORDER BY id DESC
                    """
                ).fetchall()
                if rows:
                    conn.execute(
                        """
                        UPDATE images
                        SET indexing_status = 'queued'
                        WHERE indexing_status = 'indexing'
                           OR extracted_text = '(indexing in background...)'
                        """
                    )
            for row in rows:
                img_id = row["id"]
                p = Path(row["image_path"])
                if p.is_file():
                    self.enqueue(
                        image_id=img_id,
                        dest_path=p,
                        safe_name=row["image_name"],
                        user_id=row["user_id"] or 1,
                        priority=5,  # Lower priority than live user uploads (0/1)
                    )
                    recovered += 1
            if recovered:
                print(f"[SyncWorker Recovery] Re-queued {recovered} pending images from SQLite.")
        except Exception as exc:
            print(f"[SyncWorker Recovery Error] {exc}")
        return recovered

    def _ensure_workers_started(self):
        with self._lock:
            # Clean up dead threads
            self._workers = [w for w in self._workers if w.is_alive()]
            while len(self._workers) < self._num_workers:
                idx = len(self._workers) + 1
                t = threading.Thread(
                    target=self._worker_loop,
                    name=f"DocuLens-SyncWorker-{idx}",
                    daemon=True,
                )
                t.start()
                self._workers.append(t)

    def enqueue(
        self,
        image_id: int,
        dest_path: Path,
        safe_name: str,
        user_id: int,
        priority: Optional[int] = None,
    ) -> None:
        """
        Enqueues an uploaded image for asynchronous background AI indexing.
        Priority:
          0 = Urgent/Important (PAN card, Aadhaar, receipts, college documents, recent)
          1 = Standard (recent photos)
          2 = Bulk archive (older gallery photos)
        """
        self._ensure_workers_started()

        if priority is None:
            name_lower = safe_name.lower()
            # Fast keyword heuristic for document priority
            tokens = set(re.findall(r"[a-z0-9]+", name_lower))
            if tokens & PRIORITY_DOCUMENT_KEYWORDS:
                priority = 0
            else:
                priority = 1

        job = SyncJob(
            image_id=image_id,
            dest_path=dest_path,
            safe_name=safe_name,
            user_id=user_id,
            priority=priority,
        )

        with self._lock:
            self._total_submitted += 1
            seq = next(self._seq)

        self._queue.put((priority, seq, job))

    def get_status(self) -> Dict[str, Any]:
        """Returns live multi-worker sync diagnostics and active task lists for mobile UI."""
        with self._lock:
            q_size = self._queue.qsize()
            active_files = list(self._active_jobs.values())
            is_active = (q_size > 0) or (len(active_files) > 0)
            return {
                "queued": q_size,
                "active": len(active_files),
                "active_files": active_files,
                "current_file": active_files[0] if active_files else None,
                "completed": self._total_completed,
                "failed": self._total_failed,
                "total": self._total_submitted,
                "is_active": is_active,
                "num_workers": self._num_workers,
            }

    def _worker_loop(self):
        while True:
            try:
                priority, seq, job = self._queue.get()
                if job is None:
                    break

                with self._lock:
                    self._active_jobs[job.image_id] = job.safe_name

                database.update_image_indexing_status(job.image_id, "indexing")
                failed = False
                try:
                    self._process_single_job(job)
                except Exception as proc_err:
                    failed = True
                    print(f"[SyncWorker Error] Job {job.image_id} ({job.safe_name}) failed: {proc_err}")
                    traceback.print_exc()
                finally:
                    with self._lock:
                        if failed:
                            self._total_failed += 1
                        else:
                            self._total_completed += 1
                        self._active_jobs.pop(job.image_id, None)
                    database.update_image_indexing_status(job.image_id, "failed" if failed else "completed")

                # Invalidate search cache so newly completed document is searchable immediately
                try:
                    from app.main import invalidate_search_cache
                    invalidate_search_cache()
                except Exception:
                    pass

            except Exception as e:
                print(f"[SyncWorker Queue Error] {e}")
                with self._lock:
                    if "job" in locals() and job:
                        self._active_jobs.pop(job.image_id, None)
            finally:
                self._queue.task_done()

    def _process_single_job(self, job: SyncJob):
        t_job_start = time.perf_counter()
        dest_path = job.dest_path
        if not dest_path.exists():
            print(f"[SyncWorker] Destination file {dest_path} not found on disk, skipping.")
            raise FileNotFoundError(f"Indexed image is missing: {dest_path}")

        # 1. Duplicate & Near-Duplicate Detection (Phase 4 Step 5 - Isolated to Tenant)
        dupe_res = check_duplicate(dest_path, exclude_image_id=job.image_id, user_id=job.user_id)
        is_dupe = 1 if dupe_res.get("is_duplicate") else 0
        canon_id = dupe_res.get("canonical_id")
        dupe_sim = float(dupe_res.get("similarity", 0.0)) if is_dupe else 0.0
        dupe_match_type = dupe_res.get("match_type", "unique") if is_dupe else "unique"
        sha256_hash = dupe_res.get("sha256_hash", "")
        phash = dupe_res.get("phash", "")
        doc_sha256 = sha256_hash or compute_document_hash(dest_path)

        # 2. Extract Steganography payload
        stego_text = extract_stego_text(dest_path)

        # 3. EasyOCR Multi-Orientation Adaptive Text Extraction (Phase 1 & 2)
        t_ocr_start = time.perf_counter()
        try:
            ocr_res = extract_text_adaptive(dest_path)
            text = ocr_res.get("text", "")
            word_boxes = ocr_res.get("word_boxes", [])
        except Exception as ocr_err:
            print(f"[SyncWorker OCR Exception] {ocr_err}")
            text = "(no text detected)"
            word_boxes = []
        t_ocr_s = time.perf_counter() - t_ocr_start

        if not text.strip():
            text = "(no text detected)"

        # 4. Extract Structured Entities (NER)
        entities = extract_entities(text)

        # 5. Extract Technical & Temporal Metadata
        img_meta = extract_image_metadata(dest_path, entities)

        # 6. OpenCV Visual Object Detection
        detector = get_visual_detector()
        vis_res = detector.detect_visual_objects(dest_path)
        has_visual = 1 if vis_res.get("detected") else 0

        # 7. QR Code Extraction
        qr_res = extract_qr_payloads(dest_path)
        qr_summary = qr_res.get("qr_summary", "")
        if qr_summary:
            for qu in extract_urls(qr_summary):
                entities.setdefault("urls", [])
                if qu not in entities["urls"]:
                    entities["urls"].append(qu)
        if qr_res.get("detected"):
            has_visual = 1
            vis_res["detected"] = True
            vis_objs = vis_res.setdefault("objects", [])
            for qro in qr_res.get("qr_objects", []):
                vis_objs.append(qro)
            if qr_res.get("enriched"):
                entities["qr_metadata"] = qr_res.get("enriched")

        # 8. Update Database with full extracted metadata
        database.update_image_ocr_text(job.image_id, text)
        database.update_image_ocr_boxes(job.image_id, word_boxes)
        database.update_image_entities(job.image_id, entities)
        database.update_image_visual_metadata(job.image_id, has_visual, vis_res)
        database.update_image_metadata(
            image_id=job.image_id,
            file_size_bytes=img_meta["file_size_bytes"],
            image_width=img_meta["image_width"],
            image_height=img_meta["image_height"],
            file_format=img_meta["file_format"],
            file_modified_at=img_meta["file_modified_at"],
            exif_created_at=img_meta["exif_created_at"],
            primary_date=img_meta["primary_date"],
            gps_latitude=img_meta.get("gps_latitude"),
            gps_longitude=img_meta.get("gps_longitude"),
        )
        database.update_multimodal_payloads(
            image_id=job.image_id,
            blip_caption="",
            qr_payload=qr_summary,
            stego_payload=stego_text,
        )
        database.update_image_duplicates(
            image_id=job.image_id,
            sha256_hash=doc_sha256,
            phash=phash,
            is_duplicate=is_dupe,
            canonical_image_id=canon_id,
            duplicate_similarity=dupe_sim,
            duplicate_match_type=dupe_match_type,
        )

        # 8B. Stage 1 Complete: Mark document searchable immediately (QR + Stego + OCR + SQLite)
        database.update_image_indexing_status(job.image_id, "completed")
        t_stage1_s = time.perf_counter() - t_job_start
        print(
            f"[Timing][SyncWorker][Stage1] image_id={job.image_id} total={t_stage1_s:.2f}s ocr={t_ocr_s:.2f}s"
        )

        # 9. Stage 2 (Background CLIP regions + Linking + FAISS/Embeddings + BLIP)
        def _run_stage2(
            img_id: int,
            s_name: str,
            path: Path,
            qr_p: str,
            stego_p: str,
        ) -> None:
            t_s2_start = time.perf_counter()
            t_clip_s = 0.0
            t_emb_s = 0.0
            t_blip_s = 0.0
            try:
                t_c = time.perf_counter()
                v_search = get_visual_search_engine()
                v_search.index_document(img_id, s_name, str(path))
                t_clip_s = time.perf_counter() - t_c
            except Exception as e:
                print(f"[SyncWorker Visual Indexing Note] {e}")

            try:
                from app.linking import link_image
                link_image(img_id, persist=True)
            except Exception as link_err:
                print(f"[SyncWorker Linking Note] {link_err}")

            try:
                t_e = time.perf_counter()
                row = database.get_image_by_id(img_id)
                if row:
                    append_single_embedding(row)
                t_emb_s = time.perf_counter() - t_e
            except Exception as emb_err:
                print(f"[SyncWorker Embedding Note] {emb_err}")

            try:
                t_b = time.perf_counter()
                cap = generate_caption(path)
                if cap:
                    database.update_multimodal_payloads(
                        image_id=img_id,
                        blip_caption=cap,
                        qr_payload=qr_p,
                        stego_payload=stego_p,
                    )
                t_blip_s = time.perf_counter() - t_b
            except Exception as e:
                print(f"[SyncWorker BLIP Note] {e}")

            t_s2_total = time.perf_counter() - t_s2_start
            print(
                f"[Timing][SyncWorker][Stage2] image_id={img_id} total={t_s2_total:.2f}s "
                f"clip_regions={t_clip_s:.2f}s embeddings={t_emb_s:.2f}s blip={t_blip_s:.2f}s"
            )

        if os.getenv("SYNC_STAGE2_INLINE", "0") == "1":
            _run_stage2(job.image_id, job.safe_name, dest_path, qr_summary, stego_text)
        else:
            self._ensure_stage2_worker_started()
            self._stage2_queue.put((_run_stage2, (job.image_id, job.safe_name, dest_path, qr_summary, stego_text)))


def _detect_worker_count() -> int:
    env_w = os.getenv("DOCULENS_SYNC_WORKERS")
    if env_w and env_w.isdigit():
        return max(1, int(env_w))
    try:
        meminfo = Path("/proc/meminfo")
        if meminfo.is_file():
            for ln in meminfo.read_text().splitlines():
                if ln.startswith("MemTotal:"):
                    kb = int(ln.split()[1])
                    if kb < 2_500_000:  # < 2.5 GB RAM -> 1 worker to prevent swap thrashing
                        return 1
    except Exception:
        pass
    return 2


# Singleton instance
_sync_worker: Optional[SyncWorkerManager] = None


def get_sync_worker() -> SyncWorkerManager:
    global _sync_worker
    if _sync_worker is None:
        _sync_worker = SyncWorkerManager(num_workers=_detect_worker_count())
        threading.Thread(
            target=_sync_worker.recover_pending_jobs,
            name="DocuLens-SyncRecovery",
            daemon=True,
        ).start()
    return _sync_worker
