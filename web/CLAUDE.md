# CLAUDE.md

This file provides guidance to Claude Code when working with the EDI Parser web application.

## Project Overview

**EDI Parser Debug Tool** - A web interface for testing and debugging the `edi_scanner` gem. Built with:
- **Roda** - Lightweight Ruby web framework
- **Puma** - Web server
- **Erubi** - ERB template engine (via Roda's render plugin)
- **Tailwind CSS** - Styling via CDN (no build step)
- No database, no external runtime dependencies

## Common Commands

```bash
# Start the server
bundle exec puma -p 9292

# Or with auto-reload (if rerun is installed)
bundle exec rerun -- puma -p 9292

# Install dependencies
bundle install
```

## Architecture

### File Structure

```
web/
├── app.rb           # Main Roda application
├── config.ru        # Rack configuration
├── Gemfile          # Dependencies
└── views/
    ├── layout.erb       # Master layout (navbar, flash, Tailwind CDN)
    ├── index.erb        # Landing page with tabbed interface
    ├── results.erb      # Results display with data table
    └── _config_form.erb # Partial for field configuration
```

### Key Routes

| Route | Method | Purpose |
|-------|--------|---------|
| `/` | GET | Landing page with auto-detect and custom config tabs |
| `/analyze` | POST | Auto-detect mode - uses `EdiScanner.analyze()` then parses |
| `/parse` | POST | Custom config mode - parses with user-specified config |
| `/download-csv` | POST | Export parsed items as CSV |

### Key Methods in app.rb

| Method | Line | Purpose |
|--------|------|---------|
| `build_config_from_params()` | 98 | Converts form inputs to EdiScanner config hash |
| `generate_csv()` | 167 | Builds CSV string from parsed items array |

### Configuration Flow

1. User submits form with EDI file and optional field config
2. `build_config_from_params()` transforms form params into config hash
3. Config passed to `EdiScanner.parse()` or derived from `EdiScanner.analyze()`
4. Results rendered with items, errors, and analysis data

### Default Separators

- Segment separator: `~`
- Element separator: `*`
- Item segment: `LIN`

## Views

- **layout.erb** - Master template with navbar, flash messages, Tailwind CDN link
- **index.erb** - Tabbed interface for auto-detect vs custom configuration modes
- **results.erb** - Displays parsed items in a table, errors in sidebar, analysis summary
- **_config_form.erb** - Reusable partial for field configuration checkboxes and inputs

## Roda Plugins Used

- `render` - ERB templates from `views/` directory
- `public` - Static file serving
- `flash` - Flash message support
- `sessions` - Session handling (for flash messages)

## Pending Enhancement

Client-side pagination for large result sets. Plan exists at `/home/jay/.claude/plans/web-pagination.md`.
