// The edit check (edit_check.py) as an OpenCode plugin: what it prints is added to the tool's output.
import { spawnSync } from "node:child_process";

export const EditCheck = async () => ({
  "tool.execute.after": async (_, result) => {
    const check = spawnSync("python3", ["-I", "/tp-hook/edit_check.py", "text"], { encoding: "utf8", timeout: 60000 });
    if (check.stdout) result.output += "\n" + check.stdout;
  },
});
