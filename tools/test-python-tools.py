"""Synthetic migration checks. Optional arg: existing historical main checkout."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
BASELINE = Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else None


def run(script, *args, cwd):
    subprocess.run([sys.executable, str(script), *map(str, args)], cwd=cwd, check=True)


def test_coca(scratch):
    source = scratch / "parts"
    source.mkdir()
    pd.DataFrame([["Dog", "d", '"狗" "犬" "狗"'], ["dogs", "d", "复数"]]).to_excel(
        source / "part2_fixture.xlsx", index=False, header=False)
    pd.DataFrame([["DOG", "d", "duplicate"], ["River!", "", "河流"]]).to_excel(
        source / "part10_fixture.xlsx", index=False, header=False)
    canonical = scratch / "canonical.json"
    wrapper = scratch / "wrapper.json"
    run(ROOT / "tools/build_coca_dictionary.py", "--source", source, "--output", canonical, cwd=scratch)
    if (ROOT / "scripts/build_coca_dictionary.py").is_file():
        run(ROOT / "scripts/build_coca_dictionary.py", "--source", source, "--output", wrapper, cwd=scratch)
        assert canonical.read_bytes() == wrapper.read_bytes()
    expected = {
        "dog": {"rank": 1, "lemma": "dog", "level": 0, "definition": "狗; 犬"},
        "dogs": {"rank": 2, "lemma": "dogs", "level": 0, "definition": "复数"},
        "river": {"rank": 4, "lemma": "river", "level": 0, "definition": "河流"},
    }
    assert json.loads(canonical.read_text(encoding="utf-8")) == expected
    if BASELINE:
        # Original CLI has fixed relative input and output; create those in a disposable cwd.
        original = scratch / "original"
        (original / "data/coca20000").mkdir(parents=True)
        for sheet in source.glob("*.xlsx"):
            (original / "data/coca20000" / sheet.name).write_bytes(sheet.read_bytes())
        run(BASELINE / "scripts/build_coca_dictionary.py", cwd=original)
        assert canonical.read_bytes() == (original / "public/data/coca20000.json").read_bytes()
    print("COCA synthetic spreadsheet: ranks, deduplication and definitions PASS")


def test_frequency(scratch):
    # Explicit deterministic stand-ins for third-party word lists/morphology. They
    # exercise the real ranking algorithm, not the full installed English corpus.
    stubs = scratch / "stubs"
    stubs.mkdir()
    (stubs / "wordfreq.py").write_text(
        "def iter_wordlist(*args, **kwargs): return ['dog','dogs','colour','color','river','bad-token']\n"
        "def word_frequency(word,*args,**kwargs):\n"
        "    return {'dog':.3,'dogs':.2,'colour':.4,'color':.1,'river':.05}[word]\n")
    (stubs / "lemminflect.py").write_text(
        "def getAllLemmas(w): return {'NOUN': ['dog']} if w=='dogs' else {}\n"
        "def getAllInflections(w): return {'NNS':['dogs']} if w=='dog' else {}\n")
    (stubs / "breame.py").write_text(
        "class spelling:\n    BRITISH_ENGLISH_SPELLINGS={'colour':'color'}\n"
        "    AMERICAN_ENGLISH_SPELLINGS={'color':'colour'}\n")
    scripts = [ROOT / "tools/build_frequency.py"]
    if (ROOT / "scripts/build_frequency.py").is_file():
        scripts.append(ROOT / "scripts/build_frequency.py")
    if BASELINE:
        scripts.append(BASELINE / "scripts/build_frequency.py")
    for i, script in enumerate(scripts):
        output = scratch / f"frequency-{i}.json"
        # Fresh interpreter to avoid stale modules and ensure wrapper forwarding is tested.
        subprocess.run([sys.executable, "-c",
            "import sys,runpy; sys.path.insert(0,sys.argv.pop(1)); target=sys.argv.pop(1);"
            "sys.argv[0]=target;runpy.run_path(target,run_name='__main__')",
            str(stubs), str(script), "--output", str(output), "--top-lemmas", "3"],
            cwd=scratch, check=True)
        assert json.loads(output.read_text()) == {
            "dog": 1, "dogs": 1, "color": 2, "colour": 2, "river": 3,
        }
        assert output.read_bytes() == (scratch / "frequency-0.json").read_bytes()
    print("Frequency synthetic corpus: inflected ranks, UK/US variants and parity PASS (stub dependencies)")


with tempfile.TemporaryDirectory(prefix="wd-python-tools-") as folder:
    test_coca(Path(folder))
    test_frequency(Path(folder))
