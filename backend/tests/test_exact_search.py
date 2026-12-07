"""Unit tests for Exact Lexical Search & Inflection Engine."""

import pytest
from app.search.exact_search import tokenize, compute_exact_score, exact_search


def test_tokenize_filters_stopwords():
    """Verify stopword filtration and punctuation handling."""
    tokens = tokenize("The scholarship for the admission and student")
    assert "the" not in tokens
    assert "for" not in tokens
    assert "and" not in tokens
    assert "scholarship" in tokens
    assert "admission" in tokens
    assert "student" in tokens


def test_compute_exact_score_direct_match():
    """Direct whole-word match in document text yields 1.0."""
    score = compute_exact_score("Avneet", "AVNEET KAUR TITLE SPONSOR", "photo.jpg")
    assert score == 1.0


def test_compute_exact_score_compound_word():
    """Compound-word fragments remain recoverable without a perfect exact score."""
    score = compute_exact_score("yash", "VENUE YASHLAWNS OCT 15", "ticket.jpg")
    assert score == 0.9

    score2 = compute_exact_score("lawns", "VENUE YASHLAWNS OCT 15", "ticket.jpg")
    assert score2 == 0.9


def test_compute_exact_score_multiword_collapsed_ocr():
    """Multi-word phrase where OCR omitted spaces (e.g. 'Yash Lawns' -> 'YASHLAWNS') yields 1.0."""
    score = compute_exact_score("Yash Lawns", "VENUE YASHLAWNS OCT 15", "ticket.jpg")
    assert score == 1.0


def test_compute_exact_score_inflections():
    """Inflections (e.g. payment -> paid, upi -> okaxis) should score 1.0."""
    score = compute_exact_score("payment", "Narhari paid rent via okaxis", "cred.jpg")
    assert score == 1.0


def test_compute_exact_score_no_match():
    """Completely irrelevant queries should score 0.0."""
    score = compute_exact_score("submarine", "University admission notice 2026", "notice.jpg")
    assert score == 0.0


def test_compute_exact_score_does_not_reward_arbitrary_substrings():
    """A query embedded inside a different word must not receive an exact score."""
    score = compute_exact_score("cat", "The education department", "concatenate.jpg")
    assert score < 0.65
