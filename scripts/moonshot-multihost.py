#!/usr/bin/env python3
"""Serve three disposable Moonshot hosts on loopback. See moonshot-multihost.md."""

from contextlib import closing
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from urllib.parse import parse_qs, urlsplit


AGENT = Path(__file__).resolve().parents[1] / "target/debug/redlander-agent"
MOVE_PROJECT = "Photo Library"
HOSTS = {
    "home": ("家里", "Backup", "检查家庭备份", "备份清单，正在比对文件。", "整理相册", "相册已整理，保留了全部原片。"),
    "office": ("办公室", "Orbit", "审阅合并请求", "合并请求，正在核对测试。", "生成周报", "周报已完成，汇总了本周的三项改动。"),
    "server": ("服务器", "Gateway", "排查服务延迟", "慢请求，正在分析耗时。", "汇总访问日志", "日志汇总完成，昨日共处理 520 次请求。"),
}


def database(home):
    db = sqlite3.connect(home / ".codex/state_5.sqlite")
    db.execute("ATTACH ? AS history", (str(home / ".codex/thread_history_1.sqlite"),))
    return db


def append(db, sid, kind, text, stamp):
    ordinal = db.execute("SELECT count(*) FROM history.thread_items WHERE thread_id=?", (sid,)).fetchone()[0]
    entry = dict(id=f"{sid}-{ordinal}", type=kind, text=text)
    db.execute("INSERT INTO history.thread_items VALUES (?,?,?,?,?,?)",
               (sid, entry["id"], kind, json.dumps(entry), stamp, ordinal))
    return entry


def seed(home):
    name, project, title, progress, done, result = HOSTS[home.name]
    cwd = home / "projects" / project
    cwd.mkdir(parents=True)
    (home / ".codex").mkdir()
    now = int(time.time())
    rows = [
        ("shared", title, name + "已检查" + progress, "running", 5),
        ("result", done, result, "completed", 300),
    ]
    if home.name == "home" and os.environ.get("MOONSHOT_QA_MOVE") == "1":
        (cwd.parent / MOVE_PROJECT).mkdir()
        rows.append(("library", "清点原片", "原片清单已生成。", "completed", 360))
    if home.name == "office":
        rows.append(("plan", "确认上线计划", "办公室准备分两批上线，第一批先验证测试环境。", "completed", 1))
    if home.name == "server":
        rows.append(("failed", "检查部署健康", "测试环境健康检查超时，请检查服务状态。", "failed", 15))
    with closing(database(home)) as db, db:
        db.executescript("""
            CREATE TABLE threads (id TEXT PRIMARY KEY, name TEXT, title TEXT, preview TEXT,
                first_user_message TEXT, cwd TEXT, updated_at_ms INTEGER, updated_at INTEGER,
                model TEXT, rollout_path TEXT, tokens_used INTEGER, archived INTEGER DEFAULT 0,
                archived_at INTEGER, source TEXT DEFAULT 'cli');
            CREATE TABLE history.thread_turns (thread_id TEXT PRIMARY KEY, status TEXT,
                started_at INTEGER, completed_at INTEGER);
            CREATE TABLE history.thread_items (thread_id TEXT, item_id TEXT, item_type TEXT,
                item_json TEXT, created_at_ms INTEGER, rollout_ordinal INTEGER,
                PRIMARY KEY (thread_id, rollout_ordinal));
        """)
        for sid, heading, body, state, age in rows:
            ts = now - age
            directory = cwd.parent / MOVE_PROJECT if sid == "library" else cwd
            db.execute("INSERT INTO threads (id,title,preview,cwd,updated_at_ms) VALUES (?,?,?,?,?)",
                       (sid, heading, body, str(directory), ts * 1000))
            db.execute("INSERT INTO history.thread_turns VALUES (?,?,?,?)",
                       (sid, state, ts - 10, None if state == "running" else ts))
            append(db, sid, "userMessage", heading, ts * 1000 - 1000)
            append(db, sid, "plan" if sid == "plan" else "agentMessage", body, ts * 1000)

    if home.name == "home":
        # Simulate a desktop-only AGV gate with a pending read in the transcript.
        agv = home / ".gemini/antigravity"
        logs = agv / "brain/desktop/.system_generated/logs"
        logs.mkdir(parents=True)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 40))
        with closing(sqlite3.connect(agv / "conversation_summaries.db")) as db, db:
            db.execute("""CREATE TABLE conversation_summaries (conversation_id, title, preview,
                step_count, last_modified_time, workspace_uris, status, not_fully_idle, parent_conversation_id)""")
            db.execute("""INSERT INTO conversation_summaries
                VALUES ('desktop','查看备份报告','等待在电脑上确认读取测试报告',1,?,?,'RUNNING',1,'')""",
                       (stamp, json.dumps([cwd.as_uri()])))
        call = dict(name="read_file", arguments={"Path": str(cwd / "report.txt")})
        step = dict(type="PLANNER_RESPONSE", step_index=1, created_at=stamp, tool_calls=[call])
        (logs / "transcript.jsonl").write_text(json.dumps(step) + "\n")


def finish(home, sid, prompt=None, failed=False):
    name = HOSTS[home.name][0]
    if failed:
        text = name + "检查超时，请核对服务状态。"
    else:
        text = name + ("已收到手机回复。" if prompt else "已完成检查，测试结果已保存。")
    stamp = int(time.time() * 1000)
    with closing(database(home)) as db, db:
        if not db.execute("UPDATE threads SET preview=?, updated_at_ms=? WHERE id=?", (text, stamp, sid)).rowcount:
            sys.exit("Unknown fixture session")
        db.execute("UPDATE history.thread_turns SET status=?, completed_at=? WHERE thread_id=?",
                   ("failed" if failed else "completed", stamp // 1000, sid))
        if prompt:
            append(db, sid, "userMessage", prompt, stamp - 1)
        return append(db, sid, "agentMessage", text, stamp)


def fake_codex(home, args):
    # Only simulate resume for the seeded threads. Never execute prompt text or spawn a model.
    if args == ["--version"]:
        print("codex-cli 0.0.0-qa")
    elif (len(args) >= 5 and args[:2] == ["exec", "resume"] and args[-3] == "--"
          and (home.parent / "qa").exists()):
        root = home.parent.parent
        verify_move = (root / "move.ready").exists()
        if verify_move:
            if home.name != "home" or args[-2:] != ["result", "Check42"]:
                sys.exit("Unexpected session or prompt in workspace move test")
            with closing(database(home)) as db:
                row = db.execute("SELECT cwd FROM threads WHERE id = 'result'").fetchone()
            target = home / "projects" / MOVE_PROJECT
            if not row or Path(row[0]).resolve() != target.resolve() or Path.cwd() != target.resolve():
                sys.exit("Session and resumed process must both use the new workspace")
        item = finish(home, args[-2], args[-1])
        (root / f"{home.name}.replied").touch()
        if verify_move:
            (root / "move.verified").touch()
        print(json.dumps(dict(type="item.completed", item=item)))
        print(json.dumps(dict(type="turn.completed")))
    else:
        sys.exit("Unsupported in Moonshot QA")


def launch(home):
    seed(home)
    # The agent prepends .volta/bin even when PATH is restricted. Shadow installed CLIs.
    tools = home / ".volta/bin"
    tools.mkdir(parents=True)
    (tools / "codex").write_bytes(Path(__file__).read_bytes())
    (tools / "codex").chmod(0o700)
    for tool in ("agy", "codebuddy"):
        (tools / tool).symlink_to("/usr/bin/false")
    env = dict(HOME=str(home), USER=home.name, CODEX_HOME=str(home / ".codex"),
               PATH=f"{tools}:/usr/bin:/bin", TMPDIR=str(home), LANG="en_US.UTF-8")
    with (home / "service.log").open("xb") as log:
        return subprocess.Popen([AGENT, "serve-lan", "--listen", "127.0.0.1:0", "--name", HOSTS[home.name][0]],
                                cwd=home, env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log)


def write_invite(home, dest, process):
    deadline = time.monotonic() + 10
    while process.poll() is None and time.monotonic() < deadline:
        for line in (home / "service.log").read_text(errors="replace").splitlines():
            if line.strip().startswith("redlander://lan?"):
                query = parse_qs(urlsplit(line.strip()).query)
                if (query.get("name") != [HOSTS[home.name][0]] or not query.get("code")
                        or not query.get("pin") or urlsplit(query["url"][0]).hostname != "127.0.0.1"):
                    sys.exit("Unexpected pairing data. Rebuild the local redlander-agent.")
                dest.write_text(line.strip() + "\n")
                return
        time.sleep(0.1)
    sys.exit(f"{home.name} failed to start")


def stop(process):
    process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def serve(root, data):
    live = {}
    (data / "qa").touch()
    try:
        move = os.environ.get("MOONSHOT_QA_MOVE") == "1"
        for key in (["home"] if move else HOSTS):
            live[key] = launch(data / key)
            write_invite(data / key, root / f"{key}.invite", live[key])
        if move:
            (root / "move.ready").touch()
        (root / "ready").touch()
        names = "home" if move else "home, office and server"
        print(f"Ready on loopback. Pair {names} within 10 minutes.", flush=True)
        while live and not (root / "stop").exists():
            for key in list(live):
                if (root / f"{key}.stop").exists():
                    stop(live.pop(key))
                    (root / f"{key}.invite").unlink(missing_ok=True)
                    (root / f"{key}.stopped").touch()
                elif live[key].poll() is not None:
                    sys.exit(f"{key} stopped unexpectedly")
                elif (root / f"{key}.fail").exists():
                    finish(data / key, "shared", failed=True)
                    (root / f"{key}.fail").rename(root / f"{key}.failed")
                elif (root / f"{key}.finish").exists():
                    finish(data / key, "shared")
                    (root / f"{key}.finish").rename(root / f"{key}.finished")
            time.sleep(0.2)
    finally:
        (root / "ready").unlink(missing_ok=True)
        (root / "move.ready").unlink(missing_ok=True)
        for process in live.values():
            stop(process)
        for key in HOSTS:
            (root / f"{key}.invite").unlink(missing_ok=True)


def main():
    if Path(sys.argv[0]).name == "codex":
        fake_codex(Path(sys.argv[0]).absolute().parents[2], sys.argv[1:])
        return
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/moonshot-multihost.py <empty private directory>")
    root = Path(sys.argv[1]).resolve()
    if (not root.is_dir() or os.pathsep in str(root) or root.stat().st_uid != os.getuid()
            or root.stat().st_mode & 0o077 or any(root.iterdir())):
        sys.exit("Expected an empty directory owned by you with mode 0700. Use mktemp -d.")
    if not AGENT.is_file():
        sys.exit("Run cargo build --locked -p redlander-agent first.")
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        with tempfile.TemporaryDirectory(dir=root) as data:
            serve(root, Path(data))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
