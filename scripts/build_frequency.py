import argparse
import json
import re
from collections import defaultdict
from pathlib import Path

import lemminflect
import wordfreq
from breame import spelling

ALPHA_RE = re.compile(r"^[a-z]+$")
DEFAULT_OUTPUT = Path("public/data/frequency.json")
DEFAULT_TOP_LEMMAS = 50000


def _build_spelling_maps() -> tuple[dict[str, str], dict[str, set[str]]]:
    """Build pure-alpha UK->US canonical map and bidirectional variant sets from breame."""
    to_canonical: dict[str, str] = {}
    variants_by_canonical: dict[str, set[str]] = defaultdict(set)

    for uk, us in spelling.BRITISH_ENGLISH_SPELLINGS.items():
        uk_l = uk.lower()
        us_l = us.lower()
        if ALPHA_RE.fullmatch(uk_l) and ALPHA_RE.fullmatch(us_l):
            to_canonical[uk_l] = us_l
            variants_by_canonical[us_l].add(us_l)
            variants_by_canonical[us_l].add(uk_l)

    for us, uk in spelling.AMERICAN_ENGLISH_SPELLINGS.items():
        us_l = us.lower()
        uk_l = uk.lower()
        if ALPHA_RE.fullmatch(uk_l) and ALPHA_RE.fullmatch(us_l):
            to_canonical.setdefault(uk_l, us_l)
            canon = to_canonical.get(us_l, us_l)
            variants_by_canonical[canon].add(us_l)
            variants_by_canonical[canon].add(uk_l)

    return to_canonical, variants_by_canonical


def build_frequency_table(top_lemmas: int = DEFAULT_TOP_LEMMAS) -> tuple[dict[str, int], int]:
    if top_lemmas < 1:
        raise ValueError("top_lemmas must be positive")
    to_canonical, variants_by_canonical = _build_spelling_maps()

    # 1. Fetch pure-alpha English word frequencies from wordfreq.
    # 2a. Aggregate frequencies into lemmas via lemminflect.
    lemma_freq: dict[str, float] = defaultdict(float)
    for raw_word in wordfreq.iter_wordlist("en", wordlist="large"):
        word = raw_word.lower()
        if not ALPHA_RE.fullmatch(word):
            continue
        freq = wordfreq.word_frequency(word, "en", wordlist="large")
        if freq <= 0.0:
            continue

        raw_lemmas = lemminflect.getAllLemmas(word)
        lemmas = {
            item.lower()
            for values in raw_lemmas.values()
            for item in values
            if ALPHA_RE.fullmatch(item.lower())
        }
        if not lemmas or word in lemmas:
            lemma_freq[word] += freq
        else:
            share = freq / len(lemmas)
            for lemma in lemmas:
                lemma_freq[lemma] += share

    # 2b. Pull UK/US spelling pairs together using breame (take highest frequency).
    grouped_freq: dict[str, float] = {}
    grouped_variants: dict[str, set[str]] = {}
    for lemma, freq in lemma_freq.items():
        canon = to_canonical.get(lemma, lemma)
        if canon not in grouped_freq or freq > grouped_freq[canon]:
            grouped_freq[canon] = freq
        variants = grouped_variants.setdefault(canon, {canon})
        variants.add(lemma)
        if canon in variants_by_canonical:
            variants.update(variants_by_canonical[canon])

    # 3. Rank ONLY canonical lemmas from 1..top_lemmas by descending frequency.
    ranked_lemmas = sorted(
        grouped_freq.items(),
        key=lambda item: (-item[1], item[0]),
    )

    # 4. Expand all inflections via lemminflect back into the same table,
    #    reusing lemma rank (earliest/lowest rank wins for homographs).
    word_ranks: dict[str, int] = {}
    lemma_count = 0
    for canon, _freq in ranked_lemmas:
        base_forms = sorted(grouped_variants.get(canon, {canon}))
        expanded: set[str] = set(base_forms)
        for base in base_forms:
            for forms in lemminflect.getAllInflections(base).values():
                for form in forms:
                    form_l = form.lower()
                    if ALPHA_RE.fullmatch(form_l):
                        expanded.add(form_l)
                        form_canon = to_canonical.get(form_l, form_l)
                        if form_canon in variants_by_canonical:
                            expanded.update(variants_by_canonical[form_canon])

        # Only the shared spelling takes the earlier rank (see/saw vs saw/sawed).
        # A lemma with no remaining distinct forms must not leave a gap.
        new_forms = {
            form for form in expanded if form not in word_ranks
        }
        if not new_forms:
            continue
        lemma_count += 1
        for form in sorted(new_forms):
            word_ranks[form] = lemma_count
        if lemma_count == top_lemmas:
            break

    if lemma_count != top_lemmas or len(set(word_ranks.values())) != top_lemmas:
        raise ValueError(f"Cannot produce {top_lemmas} distinct ranks")
    return word_ranks, lemma_count


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build a rank-only English frequency.json using wordfreq, lemminflect, and breame."
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT,
        help="Output JSON path (default: public/data/frequency.json)",
    )
    parser.add_argument(
        "--top-lemmas",
        type=int,
        default=DEFAULT_TOP_LEMMAS,
        help="Number of canonical lemmas to rank (default: 50000)",
    )
    args = parser.parse_args()

    word_ranks, lemma_count = build_frequency_table(top_lemmas=args.top_lemmas)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8", newline="\n") as handle:
        json.dump(word_ranks, handle, ensure_ascii=True, separators=(",", ":"))

    size_kb = args.output.stat().st_size / 1024
    print(
        f"Wrote {len(word_ranks)} forms from {lemma_count} ranked lemmas "
        f"to {args.output} ({size_kb:.1f} KiB)"
    )


if __name__ == "__main__":
    main()
