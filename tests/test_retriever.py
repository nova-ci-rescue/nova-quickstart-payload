import math
from src.rag.retriever import _default_score, retrieve_top_k

CORPUS = [
    "fox fox",  # idx 0
    "the fox",  # idx 1
    "fox in box",  # idx 2
    "red fox jumps over red fox",  # idx 3
]


def test_retrieve_top_k_returns_expected_length_and_types():
    res = retrieve_top_k("fox", CORPUS, k=3)
    assert len(res) == 3
    assert all(len(item) == 3 for item in res)
    assert all(isinstance(item[2], float) for item in res)


def test_frequency_and_position_influence_ranking():
    res = retrieve_top_k("fox", CORPUS[:3], k=3)
    order = [idx for idx, _, _ in res]
    assert order == [0, 2, 1]
    assert res[0][2] > res[1][2] > res[2][2]


def test_retrieve_top_k_limits_to_corpus_length():
    res = retrieve_top_k("fox", ["fox"], k=5)
    assert len(res) == 1


def test_ties_break_by_index():
    res = retrieve_top_k("fox", ["fox", "fox"], k=2)
    assert [idx for idx, _, _ in res] == [0, 1]


def test_default_score_matches_manual_calculation():
    q = "red fox"
    doc = "red red red fox"
    expected = (3 / 4) * 1.0 + (1 / 4) * (1 / 4)
    assert math.isclose(_default_score(q, doc), expected, rel_tol=1e-9)
