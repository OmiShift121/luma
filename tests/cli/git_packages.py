"""Exercise the full install and restore workflow using local, throwaway Git repos."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check(compiler, root):
    env = os.environ.copy()
    env.update(GIT_CONFIG_GLOBAL=str(root / "gitconfig"), GIT_CONFIG_NOSYSTEM="1",
               GIT_TERMINAL_PROMPT="0")

    def run(cwd, *args, error=None):
        result = subprocess.run(args, cwd=cwd, env=env, timeout=25, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if error is None:
            assert result.returncode == 0, (args, result.stdout, result.returncode)
        else:
            assert result.returncode in (1, 2) and error in result.stdout, (args, result.stdout)
        return result.stdout.strip()

    def publish(directory):
        run(directory, "git", "add", ".")
        run(directory, "git", "-c", "user.name=Example", "-c", "user.email=dev@example.org",
            "commit", "-qm", "fixture")
        return run(directory, "git", "rev-parse", "HEAD")

    def create(directory):
        directory.mkdir()
        run(directory, "git", "init", "--quiet", "--object-format=sha1")

    leaf = root / "leaf"
    create(leaf)
    (leaf / "luma.toml").write_text('[package]\nname = "leaf"\n[lib]\nentry = "lib.lm"\n')
    (leaf / "lib.lm").write_text('export function value(): i64 { return 21; }\n')
    first = publish(leaf)
    (leaf / "lib.lm").write_text('export function value(): i64 { return 22; }\n')
    latest = publish(leaf)
    # Simulate a remote dependency without internet access or third-party code.
    url = "https://example.invalid/repo"
    run(root, "git", "config", "--global", f"url.{leaf.as_uri()}.insteadOf", url)
    repo = root / "git source"
    create(repo)
    parent = repo / "modules/twice"
    parent.mkdir(parents=True)
    (parent / "entry.lm").write_text('import { value } from "leaf";\n'
                                     'export function answer(): i64 { return 2 * value(); }\n')
    child = parent / "luma.toml"
    child.write_text('[package]\nname="twice"\n[lib]\nentry="entry.lm"\n[dependencies]\n'
                     f'leaf={{rev="{first}", git="{url}"}}\n')
    revision = publish(repo)
    run(root, compiler, "new", "app")
    app = root / "app"
    manifest = app / "luma.toml"
    source = app / "src/main.lm"
    source.write_text('import { answer } from "twice";\nprintln(answer());\n')
    lock = app / "luma.lock"
    install = [compiler, "install"]
    add = [*install, "--git", repo.as_uri(), "--rev", revision, "--subdir", "modules/twice"]
    original = manifest.read_bytes()
    run(app, *install, "--locked", error="luma.lock")
    run(app, *add, "--offline", error="offline")
    for rev in ("main", revision[:12], "x" * 40, revision + "0"):
        run(app, *install, "--git", repo.as_uri(), "--rev", rev, error="40 lowercase")
    for sub in ("..", ".git", "x//y", "a/../b", "a/", "/tmp", "x\\y", "C:/test"):
        run(app, *add[:-1], sub, error="--subdir")
    for urlarg in ("-q", "ftp://example.org", "https://user@example.org/x", 'https://host/abc"'):
        run(app, *install, "--git", urlarg, "--rev", revision, error="https://")
    assert not lock.exists() and manifest.read_bytes() == original
    run(app, *add[:-1], "missing", error="luma.toml")
    assert not lock.exists() and manifest.read_bytes() == original
    tmp = app / ".luma.lock.tmp"
    tmp.write_text("untouched")
    run(app, *add, error="cannot update luma.lock")
    assert tmp.read_text() == "untouched" and manifest.read_bytes() == original
    tmp.unlink()
    run(app, *add)
    pinned = manifest.read_bytes()
    locked = lock.read_bytes()
    assert b'git = "' in pinned and b'subdir = "modules/twice"' in pinned
    assert locked.count(b"[[package]]") == 2 and first.encode() in locked and revision.encode() in locked
    assert latest.encode() not in locked and not list(app.glob(".luma.*.tmp"))
    run(app, *add)
    assert pinned == manifest.read_bytes() and locked == lock.read_bytes()
    assert run(app, compiler, "run") == "42"
    assert run(root, compiler, "app/src/main.lm") == "42"
    run(app, *install, "--offline", "--locked")
    lock.write_bytes(locked.replace(first.encode(), latest.encode()))
    run(app, *install, "--locked", error="stale")
    run(app, *install, "--offline")
    assert lock.read_bytes() == locked
    manifest.write_bytes(pinned.replace(revision.encode(), first.encode()))
    run(app, *install, "--locked", error="stale")
    assert lock.read_bytes() == locked
    manifest.write_bytes(pinned)
    cache = app / ".luma"
    extra = cache / first / "extra.lm"
    extra.write_text("unexpected")
    run(app, *install, "--locked", "--offline", error="differs")
    assert extra.read_text() == "unexpected"
    extra.unlink()
    cached = cache / first / "lib.lm"
    cached.write_text("edited")
    run(app, *install, "--locked", "--offline", error="differs")
    assert cached.read_text() == "edited"
    cache.rename(root / "detached")
    run(app, compiler, "check", error="luma install")
    run(app, *install, "--locked", "--offline", error="offline")
    assert not cache.exists()
    run(app, *install, "--locked")
    assert run(app, compiler, "run", "--release") == "42"
    shutil.move(leaf, root / "leaf.old")
    run(app, *install, "--locked", "--offline")
    run(app, *install, "--git", repo.as_uri(), "--rev", "0" * 40, error="cannot fetch")
    assert manifest.read_bytes() == pinned and lock.read_bytes() == locked
    child.write_text('[package]\nname="bad"\n[lib]\nentry="entry.lm"\n[dependencies]\n'
                     'foo = { path = "../../other" }\n')
    bad = publish(repo)
    run(app, *install, "--git", repo.as_uri(), "--rev", bad,
        "--subdir", "modules/twice", error="pinned HTTPS")
    assert manifest.read_bytes() == pinned and lock.read_bytes() == locked
    manifest.write_bytes(pinned + b'local = { path = "../leaf.old" }\n')
    run(app, *install, "--locked", error="editable path")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="luma_git_") as tmp:
        check(str(Path(sys.argv[1]).resolve()), Path(tmp).resolve())
