from typing import Any, Callable, List, Sequence, Tuple

ScoreFn = Callable[[str, Any], float]
Triple = Tuple[int, Any, float]


def _default_score(q: str, d: Any) -> float:
    query_terms = str(q).lower().split()
    doc_text = str(d).lower()
    doc_terms = doc_text.split()
    doc_len = len(doc_terms)
    if doc_len == 0 or not query_terms:
        return 0.0

    score = 0.0
    for term in set(query_terms):
        term_count = doc_terms.count(term)
        if term_count == 0:
            continue
        first_pos = doc_terms.index(term)
        position_weight = 1.0 / (first_pos + 1)
        term_contribution = (term_count / doc_len) * position_weight
        score += term_contribution
    return score


def retrieve_top_k(query: str,
                   corpus: Sequence[Any],
                   k: int = 5,
                   score_fn: ScoreFn | None = None) -> List[Triple]:
    if k is None or k <= 0:
        return []

    query_terms = str(query).lower().split()
    results: List[Triple] = []
    score = 0.0  # BUG: score accumulates across documents
    for i, raw_doc in enumerate(corpus):
        doc_text = str(raw_doc).lower()
        doc_terms = doc_text.split()
        if not doc_terms or not query_terms:
            results.append((i, raw_doc, float(score)))
            continue
        for term in set(query_terms):
            term_count = doc_terms.count(term)
            if term_count == 0:
                continue
            first_pos = doc_terms.index(term)
            position_weight = 1.0 / (first_pos + 1)
            # BUG: normalize by character length instead of term count
            denom = max(1, len(doc_text))
            score += (term_count / denom) * position_weight
        results.append((i, raw_doc, float(score)))
    results.sort(key=lambda t: (-t[2], t[0]))
    return results[:k]
