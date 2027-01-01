"""A stand-in for every agent's model API (tests/agents-live.sh): python3 agents-live.py <log folder>.

Each call's first path part names the run; its JSON goes to <log folder>/<run>/<n>.json. It speaks the three
protocols the agents use (Anthropic messages, OpenAI responses and chat completions) and always answers "done".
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


def messages(model):
    block = {"type": "text", "text": ""}
    start = {"id": "m1", "type": "message", "role": "assistant", "model": model, "content": [], "stop_reason": None,
             "stop_sequence": None, "usage": USAGE}
    return [
        {"type": "message_start", "message": start},
        {"type": "content_block_start", "index": 0, "content_block": block},
        {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "done"}},
        {"type": "content_block_stop", "index": 0},
        {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None}, "usage": {"output_tokens": 1}},
        {"type": "message_stop"},
    ]


def responses(model):
    item = {"type": "message", "id": "m1", "role": "assistant", "status": "completed",
            "content": [{"type": "output_text", "text": "done", "annotations": []}]}
    usage = {**USAGE, "input_tokens_details": {"cached_tokens": 0}, "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 2}
    whole = {"id": "r1", "object": "response", "status": "completed", "model": model, "output": [item], "usage": usage}
    return [
        {"type": "response.created", "sequence_number": 0, "response": {**whole, "status": "in_progress", "output": []}},
        {"type": "response.output_item.added", "sequence_number": 1, "output_index": 0, "item": item},
        {"type": "response.output_item.done", "sequence_number": 2, "output_index": 0, "item": item},
        {"type": "response.completed", "sequence_number": 3, "response": whole},
    ]


def completions(model):
    base = {"id": "c1", "object": "chat.completion.chunk", "created": 1, "model": model}
    usage = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
    return [
        {**base, "choices": [{"index": 0, "delta": {"role": "assistant", "content": "done"}, "finish_reason": None}]},
        {**base, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": usage},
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
        with open(f"{LOG}/{run}/{next(COUNT)}.json", "w", encoding="utf-8") as f:
            json.dump(body, f)
        if path.endswith("/count_tokens"):
            self.answer("application/json", '{"input_tokens": 1}')
            return
        reply = messages if path.endswith("/messages") else responses if path.endswith("/responses") else completions
        events = [(f"event: {e['type']}\n" if "type" in e else "") + f"data: {json.dumps(e)}\n\n" for e in reply(body.get("model"))]
        self.answer("text/event-stream", "".join(events) + ("data: [DONE]\n\n" if reply is completions else ""))


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("", 3129), Model)
    print("listening", flush=True)
    server.serve_forever()
