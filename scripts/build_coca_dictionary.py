import json
import re
from pathlib import Path

import pandas as pd

SOURCE_DIR = Path("data/coca20000")
OUTPUT_PATH = Path("public/data/coca20000.json")


def get_lemma(text: str) -> str:
    return re.sub(r"[^a-z]", "", text.lower())


def extract_definition(raw: str) -> str:
    if not isinstance(raw, str):
        return ""
    parts = re.findall(r'"([^"]+)"', raw)
    if parts:
        unique_parts = []
        seen = set()
        for item in parts:
            cleaned = item.strip()
            if cleaned and cleaned not in seen:
                unique_parts.append(cleaned)
                seen.add(cleaned)
        return "; ".join(unique_parts)
    return raw.strip()


def word_level(rank: int) -> int:
    if rank <= 2000:
        return 0
    if rank <= 5000:
        return 1
    if rank <= 9000:
        return 2
    if rank <= 15000:
        return 3
    return 4


def main() -> None:
    files = sorted(
        SOURCE_DIR.glob("part*.xlsx"),
        key=lambda p: int(re.search(r"part(\d+)_", p.name).group(1)),
    )
    if not files:
        raise FileNotFoundError(f"No COCA spreadsheets in {SOURCE_DIR}")
    dictionary: dict[str, dict] = {}
    rank = 0
    for file_path in files:
        df = pd.read_excel(file_path, header=None)
        for word, _pron, definition in df.itertuples(index=False, name=None):
            rank += 1
            if not isinstance(word, str):
                continue
            lemma = get_lemma(word)
            if not lemma or lemma in dictionary:
                continue
            dictionary[lemma] = {
                "rank": rank,
                "lemma": lemma,
                "level": word_level(rank),
                "definition": extract_definition(definition),
            }

    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUTPUT_PATH.open("w", encoding="utf-8") as handle:
        json.dump(dictionary, handle, ensure_ascii=False)

    print(f"Wrote {len(dictionary)} entries to {OUTPUT_PATH}")


if __name__ == "__main__":
    main()
