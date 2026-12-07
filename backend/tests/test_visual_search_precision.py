import numpy as np

from app.visual_refinement.clip_refiner import (
    DEFAULT_VISUAL_THRESHOLD,
    VisualRefiner,
)


def test_visual_search_excludes_weak_cosine_matches():
    refiner = VisualRefiner.__new__(VisualRefiner)
    query = np.zeros(512, dtype=np.float32)
    query[0] = 1.0
    weak = query.copy()
    weak[0] = 0.29
    weak[1] = np.sqrt(1.0 - weak[0] ** 2)
    strong = query.copy()
    strong[0] = 0.31
    strong[1] = np.sqrt(1.0 - strong[0] ** 2)

    regions = [
        {
            "id": 1,
            "image_id": 1,
            "user_id": 1,
            "embedding_blob": weak.tobytes(),
        },
        {
            "id": 2,
            "image_id": 2,
            "user_id": 1,
            "embedding_blob": strong.tobytes(),
        },
    ]

    matches = refiner.score_candidate_regions(
        query.reshape(1, -1), regions, threshold=DEFAULT_VISUAL_THRESHOLD
    )

    assert 1 not in matches
    assert 2 in matches
