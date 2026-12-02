// Runs a project's Project tree module (the profile's `tree`) and writes what it returns.
//
//   node project-tree-runner.mjs <module> <project root> <output file>
//
// The module's default export is `async ({ root, tree }) => [entry…]`, where each entry is
// `tree(name, host, [{ path, file }…])`; a group may push more trees as children with
// `group: true` (and `collapsed: true`). The answer goes to a file, never stdout, so
// anything the module prints stays in the log.
//
//   { "ok": true, "entries": [ … ] }      or      { "ok": false, "error": "…", "stack": "…" }
import { writeFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const [modulePath, root, output] = process.argv.slice(2);

// The supervisor web app's `tree`, unchanged: routes sorted by path, one node per segment.
export function tree(name, host, routes) {
  const root = { name, host, path: "", children: [] };
  for (const r of [...routes].sort((a, b) => a.path.localeCompare(b.path))) {
    let node = root;
    const segs = r.path.split("/").filter(Boolean);
    if (!segs.length) { Object.assign(root, { page: true, file: r.file }); continue; }
    segs.forEach((seg, i) => {
      let child = node.children.find((c) => c.seg === seg);
      if (!child) node.children.push((child = { seg, path: "/" + segs.slice(0, i + 1).join("/"), children: [] }));
      node = child;
    });
    Object.assign(node, { page: true, file: r.file });
  }
  return root;
}

function finish(payload, code) {
  writeFileSync(output, JSON.stringify(payload));
  process.exit(code);
}

try {
  if (!modulePath || !root || !output) throw new Error("usage: project-tree-runner.mjs <module> <project root> <output file>");
  const module = await import(pathToFileURL(modulePath).href);
  if (typeof module.default !== "function") throw new Error("the module has no default export; it must be `export default async ({ root, tree }) => [entry…]`");
  const entries = await module.default({ root, tree });
  if (!Array.isArray(entries)) throw new Error("the module's default export must return an array of entries, one `tree(name, host, routes)` per entry point");
  finish({ ok: true, entries }, 0);
} catch (error) {
  const message = error instanceof Error ? `${error.name}: ${error.message}` : String(error);
  finish({ ok: false, error: message, stack: error instanceof Error && error.stack ? String(error.stack) : "" }, 1);
}
