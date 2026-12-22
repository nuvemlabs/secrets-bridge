# Secrets-Bridge Workflow State

## Status: COMPLETED (Tasks 10-19)

## Plan

### Task 10: Initialize repository (DONE)
1. Create directory structure: providers, outputs, lib, tests/fixtures, examples
2. Initialize git repo
3. Create MIT LICENSE (Copyright 2026 NuvemLabs)
4. Create .gitignore (*.bak, *.tmp, .DS_Store, .env.*, *.postman_environment.json)
5. Commit: `init: repository structure with MIT license`

### Task 11: YAML manifest parser (DONE)
1. Create lib/manifest.py - Python3 YAML parser with PyYAML fallback to built-in
2. Support CLI: project, secrets <env>, outputs <env>, envs, azure-config <env>
3. Built-in parser handles: indentation nesting, lists, kv pairs, quoted strings, booleans, comments, empty lines
4. Create tests/fixtures/sample-manifest.yml
5. Create tests/test_manifest_parser.sh with 7 test cases
6. Run tests, commit

### Task 12: Azure provider (DONE)
1. Create providers/azure.sh with functions: check, set_subscription, fetch_keyvault, fetch_apim_subscription, fetch_apim_named_value, fetch dispatcher
2. Create tests/test_azure_provider.sh with az CLI mocks
3. Test each function, validate error handling
4. Commit

### Task 13: Postman output generator (DONE)
1. Create outputs/postman_template.py + outputs/postman.sh
2. Create test fixture and tests
3. Commit

### Task 14: Bruno output generator (DONE)
1. Create outputs/bruno.sh for .bru format generation
2. Create test and commit

### Task 15: Dotenv output generator (DONE)
1. Create outputs/dotenv.sh + outputs/dotenv_helper.py
2. Create test and commit

### Task 16: Main CLI (secrets-bridge.sh)
1. Create secrets-bridge.sh with dependency check (secrets lib), component sourcing
2. Manifest discovery (.secrets-manifest.yml or --manifest flag)
3. Commands: validate, plan, fetch, generate, sync, status, --version, --help
4. Create tests/test_cli.sh with 7+ test cases
5. Run tests, commit

### Task 17: Installer (install.sh)
1. Check nuvemlabs/secrets dependency
2. Install to ~/.local/lib/secrets-bridge/
3. Symlink to ~/.local/bin/secrets-bridge
4. Commit

### Task 18: README.md
1. Follow style of ~/repos/secrets/README.md
2. Include: badges, problem statement, data flow, quick start, CLI ref, manifest ref, etc.
3. Commit

### Task 19: Example manifest
1. SIT, UAT and PRE environments shaped like a real Postman/Bruno project
2. Neutral example names (project `demo-api`, `kv-demo-{env}`, `apim-demo-{env}`, `rg-demo-{env}`, `DEMO_SIT`/`DEMO_SHARED_SIT`) (D10)
3. Shows keyvault, apim-subscription, apim-named-value, a per-secret `azure_subscription` override and postman/bruno/dotenv outputs
4. Commit

## Log
- Starting implementation of Tasks 10-15
- Task 10: Created repo structure, LICENSE (MIT 2026 NuvemLabs), .gitignore. Committed.
- Task 11: Created lib/manifest.py with PyYAML + built-in fallback parser. 16 tests pass. Committed.
- Task 12: Created providers/azure.sh with KV, APIM sub, APIM NV fetch functions + dispatcher. 19 tests pass. Committed.
- Task 13: Created outputs/postman_template.py + outputs/postman.sh. 15 tests pass. Committed.
- Task 14: Created outputs/bruno.sh for .bru format generation. 11 tests pass. Committed.
- Task 15: Created outputs/dotenv.sh + outputs/dotenv_helper.py. 15 tests pass. Committed.
- All 76 tests across 5 suites pass. 6 atomic commits made.
- Starting Tasks 16-19 implementation
- Task 16: Created secrets-bridge.sh CLI with validate, plan, fetch, generate, sync, status, --version, --help. 21 tests pass. Committed.
- Task 17: Created install.sh with secrets dependency check, installs to ~/.local/lib/secrets-bridge/, symlinks to ~/.local/bin/. Committed.
- Task 18: Created README.md following secrets lib style: badges, problem/dataflow, quick start, CLI ref, manifest ref, Azure setup, output formats, security model. Committed.
- Task 19: Created examples/.secrets-manifest.yml with SIT/UAT/PRE environments and Postman variable names. Committed. (Names neutralised later, D10.)
- All 97 tests across 6 suites pass. 4 atomic commits made for Tasks 16-19.

## Open
Checks still to run, carried over from the retired v1.0.0 next-steps plan (removed in card #154); the rest of it is covered by CI, the test suites and v1.1.x.
- README examples: run every command example in the README and confirm the output matches what it documents.
- Concurrent sync: `secrets-bridge sync sit` and `sync uat` in parallel both succeed against the real wallet. The keychain race is fixed (D13: each environment has its own cache entries, tests/test_sources.sh covers the separation); still to run once for real, and output files differ per environment.
- Performance: a manifest with 50+ secrets fetches in under 30s.
- Live integration: in the client API-test repo that uses secrets-bridge, clean the generated files, `sync sit` and `sync uat`, then its `just test` suites for sit and uat pass and `git check-ignore` confirms the generated files are ignored.

## 2026-10-03 — v1.1.0: packaging, CI, Homebrew formula

### Decisions
- D1 (2026-10-03) packaging: separate Homebrew formula `nuvemlabs/tap/secrets-bridge` with `depends_on "nuvemlabs/tap/secrets"` — assumptions: user asked for its own brew install pulling in secrets — undo: drop Formula/secrets-bridge.rb from the tap
- D2 (2026-10-03) lib lookup: SECRETS_LIB_PATH → ~/.local → next to secrets-doctor on PATH → ~/repos/secrets — assumptions: every secrets install puts the CLI in <prefix>/bin and the library in <prefix>/lib/secrets — undo: revert f46c5e3
- D3 (2026-10-03) release: shipped feat/wallet-bitwarden-sources in v1.1.0 — assumptions: its suites pass and it was already installed and in use locally — undo: none needed (additive feature)
- D4 (2026-10-06) manifest: a string `secret` is the Key Vault name (source field), a boolean `secret` is the sensitivity flag — assumptions: no manifest uses a string `secret` as a flag — undo: revert the "Keep the Key Vault secret name" commit
- D5 (2026-10-06) reporting: az stderr is no longer discarded; fetch prints one reason line per failed source, sync names the failed secrets and the untouched output files, and generate prints absolute paths plus any missing values; a failed sync still writes no files — assumptions: provider errors never echo secret values (az errors do not) — undo: revert the "Say why a fetch failed" commit
- D6 (2026-10-19) reporting: bw stderr is no longer discarded either, and a missing custom field says so; `bw status` in the check stays silenced (it is a probe) — assumptions: bw errors ("Not found.", "More than one result was found…", "You are not logged in.") never echo secret values, so D5 holds — undo: revert the "Show the Bitwarden error" commit
- D7 (2026-11-07) outputs: generated files are made 0600 in place (created under umask 077, an existing file chmod-ed before it is truncated) rather than mktemp+mv, so symlinked/hard-linked output paths and the old non-atomic write behaviour stay as they were — assumptions: nothing relies on these files being group/world-readable — undo: revert the "owner-only" commit
- D8 (2026-11-07) status: `status` reads the keychain through the library resolved at startup (SECRETS_LIB_FILE, same as `generate`) instead of its own lookup, which preferred ~/.local over SECRETS_LIB_PATH and skipped the secrets-doctor path — assumptions: nobody relied on `status` ignoring SECRETS_LIB_PATH — undo: revert the status commit
- D9 (2026-11-17) bitwarden: a locked vault waits for dotfiles' `bw-unlock --wait` (once per fetch run, in the fetch loop's own shell so its note reaches the terminal); unauthenticated/unavailable fail at once; the export hint stays only without bw-unlock. The check was never called on the fetch path before; it now gates the first Bitwarden source of a run and a failed check marks later Bitwarden sources "vault not unlocked" without re-waiting — assumptions: bw-unlock's `--wait` contract (0 once unlocked, 1 on timeout) as in dotfiles; `validate` stays a presence probe and never waits — undo: revert 731a53c
- D10 (2026-11-20) examples: the shipped example manifest and the test fixtures use made-up names (`demo-api`, `kv-demo-{env}`, `apim-demo-{env}`, `rg-demo-{env}`, `DEMO_SIT`, `DEMO_SHARED_SIT`, example.com URLs, all-zero client IDs) instead of a client project's Azure names, tenant, URLs and app client IDs, which Homebrew/AUR installed for every user; the example also gains an apim-named-value entry and a per-secret `azure_subscription` override so it shows every Azure source — assumptions: nobody copies the example expecting the old client values; the old names stay in git history and the v1.0.0/v1.1.0 tarballs (rewriting history is Daniel's call) — undo: revert the card #527 commits
- D11 (2026-12-03) outputs: dotenv values that need quoting are single-quoted (literal in bash, dotenvy/just, python-dotenv, compose); a value holding `'` stays double-quoted with `\`, `"`, `$` and backtick escaped. This also turns quoted values without `$` (e.g. a space) from `"…"` into `'…'`; they load the same — assumptions: no consumer parses the .env line text itself rather than loading it — undo: revert the card #604 commits
- D12 (2026-12-03) azure: every az call names its subscription (`--subscription`, also on `az rest` so the token comes from that subscription's tenant) instead of `az account set`; the env subscription is checked read-only with `az account show --subscription`, and a per-secret `azure_subscription` applies to that fetch only. The bad-subscription error now reads "Cannot use Azure subscription '<s>' for environment '<env>'" instead of "Failed to set …" — assumptions: `--subscription` is az's global argument on keyvault, apim, account show and rest (could not run real az in the headless run; mocks only) — undo: revert the card #603 commits
- D13 (2026-12-23) cache: the keychain cache service is `secrets-bridge:<project>:<env>` (one helper, `_cache_service`, used by fetch, generate and status) instead of `secrets-bridge:<project>`; environments reuse secret names, so `generate uat` after `sync sit` wrote SIT's values into UAT's files. Old `secrets-bridge:<project>` entries are left in the keychain: removing them is a deletion, Daniel's call. After upgrading, each environment needs one `sync` — assumptions: nobody reads the cache entries outside secrets-bridge; wallet sources keep their own service (subshell in providers/wallet.sh) — undo: revert the card #702 commits (the old shared entries are still there to read)

### Log
- f46c5e3 lib lookup via secrets-doctor, relative symlink walk, install.sh PREFIX/DESTDIR, tests/test_install.sh
- d17e8cf README install channels, CI (shellcheck + suites on Linux/macOS vs secrets v1.1.1), validate output fix, PKGBUILD
- v1.1.0 tagged + GitHub release; tap formula installed, `brew test` passes, `brew audit --strict --online` clean; fresh-HOME brew-only run finds the brew secrets library
- AUR: ~/repos/aur-nuvemlabs-secrets-bridge committed, push waits on an AUR account (see ~/repos/secrets/workflow_state.md)
- 2026-10-06 `just sync sit` in td/api-tests failed 3/28: inline keyvault specs lost `secret` (D4). Fixed, reporting improved (D5), all suites pass, reinstalled to ~/.local, SIT sync 28/28
- 2026-10-19 v1.1.1 prepared (card #153): 1b40ed8 bumps BRIDGE_VERSION and is the commit to tag v1.1.1 (carries fe78f55, 6821f93, e10976f); formula tag/revision, PKGBUILD pkgver and .SRCINFO point at it. Tag push, GitHub release, tap and AUR pushes wait on Daniel
- 2026-10-20 card #154: the next-steps plan file (still described v1.0.0 and CI to be set up) removed; its still-open checks moved to "Open" above
- 2026-11-07 card #376: output files 0600 (D7), resolved secret JSON moved off python3 argv (stdin/env), keychain read takes the name as a positional parameter; all suites + CI shellcheck pass. `cmd_status` (secrets-bridge.sh, `bash -c "... secret '$name'"`) has the same name-as-shell pattern; left for its own card
- 2026-11-07 card #378: `status` passes service, library path and secret name to the keychain read as positional parameters (a name with a quote and $(...) ran as shell); lookup unified (D8); tests/test_cli.sh Test 12; all suites + CI shellcheck (0.10.0) pass
- 2026-11-17 card #510: Bitwarden provider waits for bw-unlock (D9); tests/test_bitwarden_provider.sh (stub bw/bw-unlock on a built PATH, incl. no-bw-unlock fallback) + locked-vault cases in tests/test_sources.sh; all 9 suites + CI shellcheck (0.10.0) pass
- 2026-11-20 card #527: example manifest, test fixtures and output-test project name use neutral demo names (D10); all 9 suites + CI shellcheck (0.10.0) pass; `validate` and `plan sit|uat|pre` parse the new example. Ships with the next release, not the pending v1.1.1 tag
- 2026-12-03 card #604: dotenv writer single-quotes values with `$`/backticks (D11); a sourced `KEY="$(...)"` ran the command and `ab$cd` loaded as `ab`. tests/test_dotenv_output.sh Test 10 round-trips `ab$cd`, `x${HOME}y`, backticks, `$(id)`, `it's $5` and a space through `bash -c 'set -a; source'` with a command-ran canary; `just` dotenv-load reads them exactly too; all 9 suites + CI shellcheck (0.10.0) pass
- 2026-12-03 card #603: no more `az account set` (D12); a sync left every terminal's az default on that environment's subscription and parallel syncs raced on it. tests/test_azure_provider.sh logs mock az argv (no `account set`, `--subscription` on every call, none when empty); tests/test_sources.sh `azsubs`/`azsubs-nodefault` check override B then env A, and no flag after an override without an env subscription (13 of these fail on the old code); all 9 suites + CI shellcheck (0.10.0) pass. Real-az check still open: sync one environment and confirm `az account show` in another terminal is unchanged
- 2026-12-23 card #702: per-environment cache namespace (D13). tests/test_sources.sh `sit`/`uat` share CLIENT_SECRET from different vaults: `status uat` and `generate uat` before a uat fetch say missing and write no SIT value, then each generate writes its own value and the mock store holds one entry per environment (5 of these fail on the old code); all 9 suites + CI shellcheck (0.10.0) pass. Release waits on the pending v1.1.1 tag (card #377)
