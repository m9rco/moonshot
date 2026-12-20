"""Disposable AGV project and question bridge. Never contacts a real assistant."""
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import sqlite3
from threading import Thread
import time


def start_bridge(home, root):
    agv = home / ".gemini/antigravity"
    directory = home / "projects/Photo Library"
    sid = "qa-new"
    database = agv / "conversation_summaries.db"
    with closing(sqlite3.connect(database)) as db, db:
        db.execute("ALTER TABLE conversation_summaries ADD COLUMN project_id TEXT DEFAULT ''")
    descriptions = [
        ("在哪个目录处理？", ["当前工作区", "其他目录"], False),
        ("需要哪些助手？", ["Codex", "Antigravity"], True),
        ("图标如何呈现？", ["保留原色", "单色", "跟随系统"], False),
    ]
    native, transcript = [], []
    for i, (prompt, options, multi) in enumerate(descriptions):
        items = [dict(id=f"opt-{i}-{j}", text=label) for j, label in enumerate(options)]
        native.append(dict(question=prompt, options=items, isMultiSelect=multi))
        transcript.append(dict(question=prompt, options=options, is_multi_select=multi))

    def publish():
        # Acknowledge creation before the desktop transcript and list are indexed.
        time.sleep(2)
        logs = agv / "brain" / sid / ".system_generated/logs"
        logs.mkdir(parents=True)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        steps = [
            dict(type="USER_INPUT", step_index=0, content="Check13", created_at=stamp),
            dict(type="PLANNER_RESPONSE", step_index=1, created_at=stamp,
                 tool_calls=[dict(name="ask_question", arguments=dict(questions=transcript))]),
        ]
        (logs / "transcript.jsonl").write_text("".join(json.dumps(s, ensure_ascii=False) + "\n" for s in steps))
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("""INSERT INTO conversation_summaries
                VALUES (?, '选择图标', '确认工作区', 2, ?, ?, 'RUNNING', 1, '', ?)""",
                       (sid, stamp, json.dumps([directory.as_uri()]), project["id"]))
        (root / "agv.indexed").touch()

    project = {}

    class Bridge(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            method = self.path.rsplit("/", 1)[-1]
            try:
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                result = self.route(method, data)
            except Exception:
                (root / "agv.invalid").touch()
                self.send_error(400)
                return
            if result is None:
                self.send_error(404)
                return
            payload = json.dumps(result).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def route(self, method, data):
            if method == "ListProjects":
                return dict(projectIds=[project["id"]] if project else [])
            if method == "ReadProjects":
                return dict(projects=[project] if project else [])
            if method == "CreateProject":
                proposed = data["project"]
                resources = proposed["projectResources"]["resources"]
                if project or resources[0]["folderUri"] != directory.as_uri():
                    raise ValueError("Unexpected project")
                project.update(proposed)
                (root / "agv.project").touch()
                return dict(project=project, projectId=project["id"])
            if method == "ReadProject":
                return dict(project=project)
            if method == "CreateConversation":
                if data["projectId"] != project["id"] or data["prompt"] != [dict(text="Check13")]:
                    raise ValueError("Unbound or unexpected conversation")
                (root / "agv.created").touch(exist_ok=False)
                Thread(target=publish, daemon=True).start()
                return dict(conversation=dict(id=sid, metadata=dict(projectId=project["id"])))
            answered = (root / "agv.answered").exists()
            state = dict(runState="IDLE" if answered else "RUNNING")
            conv = dict(id=sid, state=state, annotations=dict(title="选择图标"), metadata=dict(projectId=project.get("id", "")))
            if method == "ListConversations":
                return dict(conversations=[conv] if (root / "agv.indexed").exists() else [])
            if method == "GetConversation":
                return dict(conversation=conv) if data["conversationId"] == sid else None
            if method == "GetCascadeTrajectory" and data["cascadeId"] == sid:
                step = dict(type="CORTEX_STEP_TYPE_ASK_QUESTION", status="CORTEX_STEP_STATUS_WAITING",
                            requestedInteraction=dict(askQuestion=dict(questions=native)))
                return dict(status="CASCADE_RUN_STATUS_RUNNING",
                            trajectory=dict(cascadeId=sid, trajectoryId="qa-trajectory",
                                            steps=[] if answered else [{}, {}, step]))
            if method == "HandleCascadeUserInteraction":
                interaction = data["interaction"]
                if (data["cascadeId"], interaction["trajectoryId"], interaction["stepIndex"]) != (sid, "qa-trajectory", 2):
                    raise ValueError("Incorrect target")
                responses = interaction["askQuestion"]["responses"]
                if [r["selectedOptionIds"] for r in responses] != [["opt-0-0"], ["opt-1-0", "opt-1-1"], ["opt-2-2"]]:
                    raise ValueError("Incorrect answers")
                log = agv / "brain" / sid / ".system_generated/logs/transcript.jsonl"
                with log.open("a") as out:
                    out.write(json.dumps(dict(type="GENERIC", step_index=2, content="OK")) + "\n")
                (root / "agv.answered").touch(exist_ok=False)
                return {}
            return None

    server = ThreadingHTTPServer(("127.0.0.1", 0), Bridge)
    (agv / "daemon").mkdir()
    (agv / "daemon/hub_qa.json").write_text(json.dumps(dict(httpPort=server.server_port, csrfToken="local-qa")))
    Thread(target=server.serve_forever, daemon=True).start()
