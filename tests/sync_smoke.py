"""Offline integration checks. Use a local Git remote and a disposable home."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
WINDOWS = os.name == "nt"


def check(script, base):
    base = Path(base)
    env = {k: v for k, v in os.environ.items()
           if not k.upper().startswith(("AISETUP_", "GIT_", "GH_", "GITHUB_"))}
    env.update(HOME=str(base), GIT_CONFIG_GLOBAL=os.devnull,
               GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0",
               GIT_ALLOW_PROTOCOL="file", GIT_EDITOR="true")
    local = base / "config files"
    remote = base / "test remote.git"
    seed = base / "other machine"
    seed.mkdir()
    local.mkdir()
    env["AISETUP_CONFIG_DIR"] = str(local)
    if WINDOWS:
        launcher = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
                    "-File", str(script)] if script.suffix == ".ps1" else [str(script)]
        launcher += ["-NoPause", "-SkipMcp"]
        yes = "-Yes"
    else:
        launcher = ["bash", str(script), "--skip-mcp"]
        yes = "--yes"

    def execute(args, *, ok=True, stdin="", **extra):
        r = subprocess.run(args, cwd=base, env={**env, **extra},
                           input=stdin.encode(), stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=40)
        output = r.stdout.decode("utf-8", "replace").strip()
        assert (r.returncode == 0) == ok, (args, r.returncode, output)
        return output

    def git(directory, *args):
        return execute(["git", "-C", str(directory), *args])

    git(seed, "init", "-q", "-b", "main")
    git(seed, "config", "user.name", "Test Maintainer")
    git(seed, "config", "user.email", "maintainer@example.invalid")
    (seed / "CLAUDE.md").write_text("from origin\n")
    (seed / ".gitignore").write_text(".credentials.json\n")
    (seed / "settings.json").write_text('{"existing": true}\n')
    (seed / "check.ps1").write_text("'unexpected' | Set-Content 'executed.txt'\n")
    (seed / "sync.ps1").write_text("exit 9\n")
    git(seed, "add", ".")
    git(seed, "commit", "-qm", "Seed")
    git(seed, "clone", "--bare", "-q", str(seed), str(remote))
    git(seed, "remote", "add", "origin", str(remote))
    (local / "CLAUDE.md").write_text("keep my copy\n")
    (local / ".credentials.json").write_text("private\n")
    execute(launcher + [yes], ok=False)
    execute(launcher + [yes], ok=False, AISETUP_REPO_URL="https://test:private@github.com/example/config",
            AISETUP_GIT_NAME="Tester", AISETUP_GIT_EMAIL="test@example.invalid")
    assert not (local / ".git").exists()
    params = f"{remote}\nTest User\ntest@example.invalid\n"
    execute(launcher, stdin=params + "n\n", ok=False)
    assert (local / "CLAUDE.md").read_text() == "keep my copy\n"
    execute(launcher + [yes])
    assert (local / "CLAUDE.md").read_text() == "from origin\n"
    backups = list(base.glob("config files-backup-*/CLAUDE.md"))
    assert len(backups) == 1 and backups[0].read_text() == "keep my copy\n"
    assert git(local, "config", "--local", "user.name") == "Test User"
    assert git(local, "config", "--local", "user.email") == "test@example.invalid"
    assert not (local / "executed.txt").exists()
    config = json.loads((local / "settings.json").read_text())
    assert config["existing"]
    if shutil.which("node"):
        assert config["cleanupPeriodDays"] == 3650
    (local / "history.jsonl").write_text("private\n")
    (local / "CLAUDE.md").write_text("local update\n")
    (seed / "remote.txt").write_text("remote update\n")
    git(seed, "add", "remote.txt")
    git(seed, "commit", "-qm", "Remote edit")
    git(seed, "push", "-q", "origin", "main")
    execute(launcher + [yes])
    assert (local / "remote.txt").is_file()
    assert git(remote, "show", "main:CLAUDE.md") == "local update"
    assert "history.jsonl" not in git(remote, "ls-tree", "--name-only", "main")
    assert (local / ".credentials.json").read_text() == "private\n"
    head = git(remote, "rev-parse", "main")
    execute(launcher + [yes])
    assert head == git(remote, "rev-parse", "main")
    execute(launcher + [yes], ok=False, AISETUP_REPO_URL=str(seed))
    git(local, "add", "-f", ".credentials.json")
    execute(launcher + [yes], ok=False)
    assert head == git(remote, "rev-parse", "main")
    print(f"PASS  {script.name}  prompts, backup, identity, round trip, retry, privacy")


if __name__ == "__main__":
    scripts = [Path(s).resolve() for s in sys.argv[1:]] or (
        [ROOT / "src" / lang / "Sync-ClaudeConfig.ps1" for lang in ("zh", "en")]
        if WINDOWS else [ROOT / "Linux" / f for f in ("新電腦同步.sh", "Sync-ClaudeConfig.sh")])
    for path in scripts:
        with tempfile.TemporaryDirectory(prefix="sync-test-") as temp:
            check(path, temp)
