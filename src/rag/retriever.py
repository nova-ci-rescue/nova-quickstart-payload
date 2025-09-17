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
    sf = score_fn or _default_score
    results: List[Triple] = []
    for i, doc in enumerate(corpus):
        score = float(sf(query, doc))
        results.append((i, doc, score))
    results.sort(key=lambda t: (-t[2], t[0]))
    return results[:k]
