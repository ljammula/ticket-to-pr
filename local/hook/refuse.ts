// The refusals (refuse.py) as a pi extension: what it prints stops the tool call, and the model is told why.
import { spawnSync } from "node:child_process";

export default (pi: any) => {
  pi.on("tool_call", (event: any, ctx: any) => {
    const call = JSON.stringify({ tool_name: event.toolName, tool_input: event.input, cwd: ctx.cwd });
    const why = spawnSync("python3", ["-I", "/tp-hook/refuse.py", "text"], { encoding: "utf8", input: call, timeout: 10000 }).stdout;
    if (why) return { block: true, reason: why };
  });
};
