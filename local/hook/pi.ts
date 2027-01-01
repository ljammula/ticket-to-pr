// The edit check (edit_check.py) as a pi extension: what it prints is added to the tool's result.
import { spawnSync } from "node:child_process";

export default (pi: any) => {
  pi.on("tool_result", (event: any) => {
    const check = spawnSync("python3", ["-I", "/tp-hook/edit_check.py", "text"], { encoding: "utf8", timeout: 60000 });
    if (check.stdout) return { content: [...event.content, { type: "text", text: check.stdout }] };
  });
};
