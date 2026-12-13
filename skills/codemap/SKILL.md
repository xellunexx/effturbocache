---
name: codemap
description: Generate a zero-dependency @line symbol, HTTP route, and SQL table index (CODEMAP.md) in milliseconds with zero LLM tokens so coding agents jump directly to targeted slices instead of blindly reading 40-80 whole files.
---

# Zero-Dep Universal Codemap (`codemap`)

Run a deterministic repository map **before** reading code or delegating a worker turn.

## When to Use
- Before planning or editing any unfamiliar or multi-file repository (`JS`, `TS`, `MJS`, `Python`, `PowerShell`).
- Before writing or updating a v5.1 worker brief (`COAST-CLEAR` navigation map for Slice 1..N).
- After any slice commits new modules, routes, classes, or SQL migrations so `@line` locators never go stale.

## Usage
```bash
effturbocache codemap --root . --out ./CODEMAP.md
```
Or directly via Node:
```bash
node scripts/gen-codemap.mjs --root /path/to/repo --out ./CODEMAP.md
```

## How Agents Must Use `CODEMAP.md`
1. **Locate first:** Read `CODEMAP.md` (typically `3–10 KB`) once instead of globbing and cat-ing dozens of files.
2. **Slice-read only:** Jump directly to the exact `StartLine..EndLine` range (`<= 150` lines) around the matched `@line` symbol, HTTP route, or table definition.
3. **Never re-read unchanged slices:** Keep your working context lean (`< 180K` tokens peak across an entire multi-item feature turn).
