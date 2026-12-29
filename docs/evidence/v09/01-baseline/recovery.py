"""Synthetic recovery rehearsal only; never opens a user's library."""
import hashlib, pathlib, sqlite3, subprocess, tempfile, shutil, sys
repo=pathlib.Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as d:
    d=pathlib.Path(d); original=d/'synthetic'; original.mkdir()
    fixture={'library.epub':b'synthetic-book','dictionary.idx':b'synthetic-index','ticket.md':b'synthetic-untracked-ticket'}
    for name,body in fixture.items(): (original/name).write_bytes(body)
    with sqlite3.connect(original/'learning.sqlite') as con:
        con.execute('CREATE TABLE saved (word TEXT, rating INTEGER, cursor TEXT)')
        con.execute("INSERT INTO saved VALUES ('synthetic',3,'chapter-2')")
    digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
    manifest={p.name:digest(p) for p in original.iterdir()}
    backup=d/'backup'; shutil.copytree(original,backup)
    # A damaged synthetic working copy does not touch the independent backup/original.
    trial=d/'damaged';shutil.copytree(original,trial);(trial/'learning.sqlite').write_bytes(b'broken')
    assert digest(trial/'learning.sqlite')!=manifest['learning.sqlite']
    restored=d/'restored';shutil.copytree(backup,restored)
    assert manifest=={p.name:digest(p) for p in restored.iterdir()}
    with sqlite3.connect(f'file:{restored}/learning.sqlite?mode=ro',uri=True) as con:
        assert con.execute('PRAGMA integrity_check').fetchone()==('ok',)
        assert con.execute('SELECT * FROM saved').fetchall()==[('synthetic',3,'chapter-2')]
    tips=['main','ios9-native','ipad-ios9'];bundle=str(d/'baseline.bundle');remote='refs/remotes/baseline/'
    git=lambda cwd,*args:subprocess.check_output(['git','-C',str(cwd),*args],stderr=subprocess.STDOUT,text=True)
    git(repo,'bundle','create',bundle,*[remote+k for k in tips]);git(repo,'bundle','verify',bundle)
    rebuilt=d/'clean-source';rebuilt.mkdir();git(rebuilt,'init','-q')
    git(rebuilt,'fetch','-q',bundle,'+refs/remotes/baseline/*:refs/heads/recovered/*')
    for tip in tips: assert git(repo,'rev-parse',remote+tip)==git(rebuilt,'rev-parse','recovered/'+tip)
    print('PASS: all three refs restored in an empty repo; four synthetic files byte-identical; restored SQLite integrity + rating + cursor match')
