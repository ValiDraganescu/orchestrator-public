import Foundation

/// The starter files of a new artifact: a working page over one table, so the agent sees the
/// whole loop (migration → named queries → `window.orc` → the page) before replacing it.
enum ArtifactTemplate {
    static func files(title: String, summary: String) -> [(String, String)] {
        let manifest: [String: String] = ["title": title, "summary": summary]
        let manifestText = (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) + "\n" } ?? "{}\n"
        return [
            (ArtifactCatalog.manifestFile, manifestText),
            (ArtifactCatalog.pageFile, page(title: title)),
            (ArtifactCatalog.queriesFile, queries),
            ("\(ArtifactCatalog.migrationsFolder)/001-init.sql", migration),
        ]
    }

    static let migration = """
    -- Applied once, in file-name order, before the database is used. Never edit a migration that
    -- has run: add 002-….sql instead. The app backs the database up before each new one.
    CREATE TABLE items (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    """

    static let queries = """
    {
      "items": {
        "sql": "SELECT id, name, created_at FROM items ORDER BY id DESC",
        "description": "Every item, newest first."
      },
      "add_item": {
        "sql": "INSERT INTO items (name) VALUES (:name)",
        "write": true
      },
      "delete_item": {
        "sql": "DELETE FROM items WHERE id = :id",
        "write": true
      }
    }

    """

    static func page(title: String) -> String {
        let escaped = title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escaped)</title>
        <style>
          :root { color-scheme: light dark; --ink: #1d1d1f; --muted: #6e6e73; --line: #e5e5ea; --ground: #ffffff; --accent: #0a66d8; }
          @media (prefers-color-scheme: dark) { :root { --ink: #f5f5f7; --muted: #98989d; --line: #3a3a3c; --ground: #1c1c1e; --accent: #4ea1ff; } }
          * { box-sizing: border-box; }
          body { margin: 0; padding: 24px; font: 14px/1.45 -apple-system, BlinkMacSystemFont, sans-serif; color: var(--ink); background: var(--ground); }
          h1 { font-size: 20px; margin: 0 0 16px; }
          form { display: flex; gap: 8px; margin-bottom: 16px; }
          input { flex: 1; padding: 6px 10px; border: 1px solid var(--line); border-radius: 6px; background: transparent; color: inherit; font: inherit; }
          button { padding: 6px 12px; border: 0; border-radius: 6px; background: var(--accent); color: #fff; font: inherit; cursor: pointer; }
          button.quiet { background: transparent; color: var(--muted); padding: 2px 6px; }
          table { width: 100%; border-collapse: collapse; }
          th, td { text-align: left; padding: 6px 8px; border-bottom: 1px solid var(--line); }
          th { color: var(--muted); font-weight: 500; font-size: 12px; }
          .error { color: #d70015; white-space: pre-wrap; }
          .empty { color: var(--muted); }
        </style>
        </head>
        <body>
        <h1>\(escaped)</h1>
        <form id="add">
          <input name="name" placeholder="New item" autocomplete="off" required>
          <button type="submit">Add</button>
        </form>
        <p id="error" class="error" hidden></p>
        <table>
          <thead><tr><th>Name</th><th>Added</th><th></th></tr></thead>
          <tbody id="rows"></tbody>
        </table>
        <script>
        // window.orc is put into the page by Orchestrator:
        //   await orc.query(name, params)  runs a query of queries.json → { rows, columns } or { changes, last_insert_rowid }
        //   await orc.select(sql, params)  any read-only SELECT
        //   await orc.batch([{ name, params }, …])  several named writes in one transaction
        //   orc.onChange(fn)               the data changed (an agent or another view wrote to it)
        const rows = document.getElementById('rows');
        const error = document.getElementById('error');

        function cell(text) { const td = document.createElement('td'); td.textContent = text; return td; }

        async function load() {
          try {
            const { rows: items } = await orc.query('items');
            rows.replaceChildren();
            if (items.length === 0) {
              const tr = document.createElement('tr');
              const td = cell('Nothing yet.'); td.colSpan = 3; td.className = 'empty';
              tr.append(td); rows.append(tr);
            }
            for (const item of items) {
              const tr = document.createElement('tr');
              const remove = document.createElement('button');
              remove.className = 'quiet'; remove.textContent = 'Delete';
              remove.onclick = () => orc.query('delete_item', { id: item.id }).then(load, show);
              const actions = document.createElement('td'); actions.append(remove);
              tr.append(cell(item.name), cell(item.created_at), actions);
              rows.append(tr);
            }
            error.hidden = true;
          } catch (e) { show(e); }
        }

        function show(e) { error.textContent = String(e.message || e); error.hidden = false; }

        document.getElementById('add').addEventListener('submit', async (event) => {
          event.preventDefault();
          const input = event.target.elements.name;
          try { await orc.query('add_item', { name: input.value }); input.value = ''; load(); } catch (e) { show(e); }
        });

        orc.onChange(load);
        load();
        </script>
        </body>
        </html>

        """
    }
}
