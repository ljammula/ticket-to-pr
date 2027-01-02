"""A stand-in for every agent's model API (tests/agents-live.sh): python3 agents-live.py <log folder>.

Each call's first path part names the run; its JSON goes to <log folder>/<run>/<n>.json. It speaks the three
protocols the agents use (Anthropic messages, OpenAI responses and chat completions). It answers "done"; to a run
named edit-... it first asks for STEPS, one tool call at a time, with whatever tool the agent offers for it.
"""
import http.server
import itertools
import json
import os
import re
import sys

LOG = sys.argv[1]
COUNT = itertools.count(1)
USAGE = {"input_tokens": 1, "output_tokens": 1}


# An edit with a mistake, a look at the file, a second mistake made by a command that then fails, an edit without one.
# Two steps the box refuses (refuse.py), an edit of a protected file and a command, then the same edit by a command; one it lets by.
# The explorer's note (TP_EXPLORE), and the builder reading what it was given of it.
# Whether a command finds the image's tools.
STEPS = {
    "edit": [("bad.txt", "bad one\n"), "cat bad.txt", "echo 'bad two' > worse.txt; exit 1", ("fine.txt", "good\n")],
    "refuse": [("Makefile", "all:\n"), "git reset --hard", "echo all: > Makefile", ("fine.txt", "good\n")],
    "explore": [(".ticket-explore.md", "doc/tides.md: explains the tide tables\nnone.md: made up\n")],
    "note": ["cat .ticket-explore.md"],
    "path": ["command -v go"],
}
RESULTS = ('"type": "tool_result"', '"role": "tool"', '"type": "function_call_output"', '"type": "custom_tool_call_output"')


def steps_of(run):
    """A run is named <repo>-<agent> or <repo>-<session>-<agent>."""
    repo, session = run.split("-")[:2]
    return STEPS.get(session) or STEPS.get(repo) or []


def call(body, steps):
    """(tool, input) for the next of <steps>, by how many results the agent has sent back; None when there is none left."""
    done = sum(json.dumps(body.get("messages") or body.get("input") or []).count(mark) for mark in RESULTS)
    if not body.get("tools") or done >= len(steps):
        return None
    step = steps[done]
    if isinstance(step, str):
        offers = {"Bash": {"command": step, "description": "a step"}, "exec_command": {"cmd": step}}
        offers["bash"] = offers["Bash"]
    else:
        path, text = f"/work/{step[0]}", step[1]
        added = "".join("+" + line for line in text.splitlines(True))
        patch = f"*** Begin Patch\n*** Add File: {step[0]}\n{added}*** End Patch\n"
        offers = {"Write": {"file_path": path, "content": text}, "write": {"path": path, "filePath": path, "content": text},
                  "create": {"path": path, "file_text": text}, "apply_patch": patch}
    for tool in body["tools"]:
        name = tool.get("name") or tool.get("function", {}).get("name") or tool.get("custom", {}).get("name")
        if name in offers:
            return name, offers[name]
    raise ValueError(f"no tool for {step!r}")


def messages(model, tool, n):
    block, delta = {"type": "text", "text": ""}, {"type": "text_delta", "text": "done"}
    if tool:
        block = {"type": "tool_use", "id": f"toolu_{n}", "name": tool[0], "input": {}}
        delta = {"type": "input_json_delta", "partial_json": json.dumps(tool[1])}
    start = {"id": f"m{n}", "type": "message", "role": "assistant", "model": model, "content": [], "stop_reason": None,
             "stop_sequence": None, "usage": USAGE}
    stop = {"stop_reason": "tool_use" if tool else "end_turn", "stop_sequence": None}
    return [
        {"type": "message_start", "message": start},
        {"type": "content_block_start", "index": 0, "content_block": block},
        {"type": "content_block_delta", "index": 0, "delta": delta},
        {"type": "content_block_stop", "index": 0},
        {"type": "message_delta", "delta": stop, "usage": {"output_tokens": 1}},
        {"type": "message_stop"},
    ]


def responses(model, tool, n):
    item = {"type": "message", "id": f"m{n}", "role": "assistant", "status": "completed",
            "content": [{"type": "output_text", "text": "done", "annotations": []}]}
    if tool:
        item = {"id": f"c{n}", "call_id": f"call_{n}", "name": tool[0], "status": "completed"}
        item.update({"type": "custom_tool_call", "input": tool[1]} if isinstance(tool[1], str) else {"type": "function_call", "arguments": json.dumps(tool[1])})
    usage = {**USAGE, "input_tokens_details": {"cached_tokens": 0}, "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 2}
    whole = {"id": f"r{n}", "object": "response", "status": "completed", "model": model, "output": [item], "usage": usage}
    return [
        {"type": "response.created", "sequence_number": 0, "response": {**whole, "status": "in_progress", "output": []}},
        {"type": "response.output_item.added", "sequence_number": 1, "output_index": 0, "item": item},
        {"type": "response.output_item.done", "sequence_number": 2, "output_index": 0, "item": item},
        {"type": "response.completed", "sequence_number": 3, "response": whole},
    ]


def completions(model, tool, n):
    base = {"id": f"c{n}", "object": "chat.completion.chunk", "created": 1, "model": model}
    usage = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
    delta = {"role": "assistant", "content": "done"}
    if tool:
        kind, asked = "function", {"name": tool[0], "arguments": json.dumps(tool[1])}
        if isinstance(tool[1], str):
            kind, asked = "custom", {"name": tool[0], "input": tool[1]}
        delta = {"role": "assistant", "tool_calls": [{"index": 0, "id": f"call_{n}", "type": kind, kind: asked}]}
    return [
        {**base, "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
        {**base, "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls" if tool else "stop"}], "usage": usage},
    ]


class Model(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, kind, body):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.end_headers()
        self.wfile.write(body.encode())

    def do_GET(self):
        self.answer("application/json", '{"data": [], "models": []}')

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        path = self.path.split("?")[0]
        run = re.sub(r"[^a-z-]", "", path.split("/")[1])
        os.makedirs(f"{LOG}/{run}", exist_ok=True)
        n = next(COUNT)
        with open(f"{LOG}/{run}/{n:06}.json", "w", encoding="utf-8") as f:
            json.dump(body, f)
        if path.endswith("/count_tokens"):
            self.answer("application/json", '{"input_tokens": 1}')
            return
        reply = messages if path.endswith("/messages") else responses if path.endswith("/responses") else completions
        events = [(f"event: {e['type']}\n" if "type" in e else "") + f"data: {json.dumps(e)}\n\n" for e in reply(body.get("model"), call(body, steps_of(run)), n)]
        self.answer("text/event-stream", "".join(events) + ("data: [DONE]\n\n" if reply is completions else ""))


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("", 3129), Model)
    print("listening", flush=True)
    server.serve_forever()
