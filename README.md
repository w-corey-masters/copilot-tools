# ResourceToolMcpServer

ResourceToolMcpServer is a dependency-free PowerShell MCP server that exposes Markdown pages as tools.

Copilot CLI supports MCP tools but not MCP resources. For small collections of latent context, this server provides a practical bridge: every Markdown page becomes a no-argument tool, its description is visible during tool discovery, and calling it returns the page body.

## Requirements

- PowerShell 7 or later (`pwsh`)
- A flat directory containing only Markdown (`.md`) files

The server itself has no module or package dependencies.

## Page format

Every page must begin with frontmatter containing **only** `name`, `title`, and `description`:

```markdown
---
name: database-architecture
title: Database Architecture
description: Explains the database architecture and its major components.
---
# Database architecture

This content is returned when the tool is called.
```

The frontmatter format is intentionally narrower than full YAML:

- All three fields are required exactly once.
- Field names are case-insensitive.
- Values must be non-empty, single-line scalars.
- Plain values, `'single-quoted values'`, and JSON-compatible `"double-quoted values"` are accepted.
- Blank lines, comments, additional fields, collections, and multiline `|` or `>` values are rejected.
- Names must match `^[a-z0-9_.-]{1,128}$`.
- Titles must be unique, ignoring case.
- Names must be unique, ignoring case.

The name is the stable machine-readable identifier used by tool calls and references from skills or agents. The title becomes the tool's display title. The description becomes its MCP tool description. The tool call returns only the Markdown after the closing `---`.

## Tool names

Machine-readable tool names are declared explicitly in frontmatter rather than derived from filenames or titles. Treat each name as a public API: changing a filename or display title does not affect references, while changing `name` is a breaking change.

Startup fails if a name is invalid or duplicated.

## Directory validation

The supplied pages directory is validated completely before the server reads stdin. Startup fails when:

- The directory does not exist or is empty.
- It contains a subdirectory, non-Markdown file, symbolic link, junction, or other reparse point.
- Any page has invalid frontmatter.
- Titles are duplicated case-insensitively.
- Tool names are duplicated case-insensitively.

Validation errors identify the offending path and are written to stderr. Protocol messages are the only output written to stdout.

## Run directly

```powershell
pwsh -NoProfile -File .\Start-ResourceToolMcpServer.ps1 -PagesPath C:\path\to\pages
```

Paths are resolved independently of the current working directory. Absolute paths and paths containing spaces are supported.

## Configure Copilot CLI

Add an entry like this to the plugin's `.mcp.json`:

```json
{
  "mcpServers": {
    "resource-tools": {
      "command": "pwsh",
      "args": [
        "-NoProfile",
        "-File",
        "${PLUGIN_ROOT}/Start-ResourceToolMcpServer.ps1",
        "-PagesPath",
        "${PLUGIN_ROOT}/pages"
      ]
    }
  }
}
```

The Copilot plugin host expands `${PLUGIN_ROOT}` before launching the process. The server does not rely on the launcher's working directory.

For the example page above, `tools/list` includes metadata equivalent to:

```json
{
  "name": "database-architecture",
  "title": "Database Architecture",
  "description": "Explains the database architecture and its major components.",
  "inputSchema": {
    "type": "object",
    "properties": {},
    "additionalProperties": false
  }
}
```

## Test

Tests use [Pester 5](https://pester.dev/) but Pester is not a runtime dependency.

```powershell
Install-Module Pester -MinimumVersion 5.0.0 -Scope CurrentUser
Invoke-Pester .\tests
```

The suite covers frontmatter and directory validation as well as subprocess-level MCP protocol behavior using the same `pwsh -NoProfile -File ... -PagesPath ...` launch shape shown above.

## Intended scale

Each page is advertised as a separate tool, so this design intentionally trades tool-list size for discoverable latent context. It is best suited to small collections—roughly ten pages—rather than large documentation sets.

## License

[MIT](LICENSE)
