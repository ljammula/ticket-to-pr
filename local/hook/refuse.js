// The refusals (refuse.py) as an OpenCode plugin: what it prints stops the tool call, and the model is told why.
import { spawnSync } from "node:child_process";

export const Refuse = async ({ directory }) => ({
  "tool.execute.before": async (call, { args }) => {
    const input = JSON.stringify({ tool_name: call.tool, tool_input: args, cwd: directory });
    const why = spawnSync("python3", ["-I", "/tp-hook/refuse.py", "text"], { encoding: "utf8", input, timeout: 10000 }).stdout;
    if (why) throw new Error(why);
  },
});
