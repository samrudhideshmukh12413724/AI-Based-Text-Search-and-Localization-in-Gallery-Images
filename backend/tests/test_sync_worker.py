from pathlib import Path

import pytest

from app.sync_worker import SyncJob, SyncWorkerManager


def test_missing_destination_file_raises_instead_of_skipping(tmp_path: Path):
    worker = object.__new__(SyncWorkerManager)
    job = SyncJob(
        image_id=1,
        dest_path=tmp_path / "missing.png",
        safe_name="missing.png",
        user_id=1,
    )

    with pytest.raises(FileNotFoundError, match="Indexed image is missing"):
        worker._process_single_job(job)
