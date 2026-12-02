# Bundled tooling — localhost subdomains

## Localhost subdomains

Vendored `setup-local-https.sh` + lib tree at `Sources/OrchestratorCore/Resources/localhost-subdomains/`, bundled into `Contents/Resources/`. Resolved by `LocalhostSubdomains.scriptPath()`. Two MCP tools: `list_localhost_subdomains` (pure read of `~/.local/dev-certs/{Caddyfile|nginx.conf}` + `domains.txt`) and `create_localhost_subdomain` (spawns a top-level plain shell, feeds `<script> https://<sub>.localhost localhost:<port>` into the PTY 250ms after spawn so the user can answer sudo prompts in that terminal).
