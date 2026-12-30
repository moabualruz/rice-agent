# Rice Agent

Released under the MIT License (see `LICENSE`).
It evolves the earlier `agent-dry` repository (now renamed) and preserves its Git history.

Cross-project tools for coding agents (Claude Code, Codex, Gemini and Antigravity, opencode,
Cursor, Hermes). Rice Agent keeps the existing verified toolbelt and adds the canonical local
instruction writer. Agents look up existing tools before acting, and when work is about to repeat
they build a verified tool first and use it for the current task.

Use `rice-agent guide` for the toolbelt details and `rice-agent guide tools` for the tool contract.
The `agent-dry` executable is a temporary one-release alias to the same implementation.

## Use

After `--`, all arguments are positional, including `--help` and `--json`. A failed or short
write to stdout changes exit 0 to 3. Other exit codes stay the same.

`install --uninstall` skips missing and foreign links. If removing an owned link fails, the
command keeps it in the receipt for retry, lists it under `skipped` in the result and exits 3.

```sh
rice-agent find watch pr checks        # look up before acting
rice-agent show pr-flow                # flags, side effects, test command
rice-agent new <name> --kind script --scope global --task <ref> --summary "Use when ..." --intent "..."
rice-agent check <name>                # admission gates G1 to G6
rice-agent install                     # link Rice Agent and global tools into ~/.local/bin
rice-agent install --remote hetzner    # hosts without Go get a bundle over SSH
rice-agent instruction render --source ~/.config/agent-instructions --output ./rendered-instructions
rice-agent instruction write --plan - < approved-instruction-plan.json
# Maintainer only: the next three lines need the private Rice Catalog and cannot be reproduced outside it.
rice-catalog resolve --project P --repository github.com/OWNER/REPO --path . --job J --harness H --preview-context --packet ./catalog-packet.json --json > ./catalog-result.json
rice-agent instruction render --source ~/.config/agent-instructions --catalog-result ./catalog-result.json --catalog-packet ./catalog-packet.json --output ./catalog-render
rice-agent instruction check --catalog-export ./catalog-render/compiled/catalog-export.json
# End of maintainer-only lines.
just deploy v0.2.3 --dry-run           # release a tag here and to every hosts.<name>.install host
rice-agent vendor check-no-dashes --into <repo> --as scripts/check-no-dashes.sh
rice-agent audit --since 14d            # is reuse happening: lookups, reimplementations, copies
```

Rendering writes only a new output directory. It does not edit instruction sources, install links,
or alter harness configuration. The Catalog result and context packet must match, be complete, and
contain no missing mandatory guidance. The output includes `catalog-export.json` as a pinned,
versioned offline bundle and `CATALOG_GUIDANCE.md` with rendered rules, plan templates and
asset-free skills, including pack revisions and entry and pack digests. The packet retains every
entry. Capability references and skills with assets stay in the JSON bundle and are not flattened
into instruction text. `instruction check` validates the bundle without Catalog access. `--source`
remains the local instruction-tree fallback, and invalid Catalog content never silently falls back
to it. Compare
the `compiled/` tree with current outputs before any separate cutover.

For migrated rules, `instruction source-plan` derives the existing writer plan directly from the
pinned export rather than maintaining a second authored payload. A mapping explicitly binds each
target to one pack revision, entry, digest and prior file hash. For example, in a scratch fixture:

```json
{
  "schema": "rice-agent/instruction-sources/v1",
  "root": "/absolute/scratch/instruction-fixture",
  "files": [{
    "path": "shared/modules/example.md",
    "before_sha256": null,
    "mode": 420,
    "ref": {"pack": "namespace/owner-core", "revision": "approved-revision", "entry": "example"},
    "digest": "sha256:<exact-entry-digest>"
  }]
}
```

Use the actual entry reference and digest from the approved export. `before_sha256` is the bare
64-character SHA-256 of an existing target, or null only when creating a new target. Mode 420 is
JSON's decimal representation of permission mode 0644. Planning writes nothing and rejects stale
snapshots, symlinks, unsafe paths, missing or empty rules, mismatched pins and duplicate ownership.
A previously materialized rule can be planned again without changing its bytes.

```sh
rice-agent instruction source-plan --catalog-export ./catalog-render/compiled/catalog-export.json --mapping ./source-mapping.json > ./source-plan.json
rice-agent instruction write --plan - < ./source-plan.json
```

Retain the approved mapping and Catalog export alongside the plan for complete lineage. Review the
plan before the separate write. Rule files are generated exports; edit their authored Guidance
entries, then resolve and approve the next pinned export. Compare every materialized rule with its
authored entry and render the scratch instruction tree before any separately authorized host cutover.
Unmapped kernel and module fallbacks are not changed. This command does not publish packs, alter
bindings or establish that an arbitrary local export was approved by Catalog.

`rice-agent instruction write --plan -` is the pinned local materializer for product-owned instruction
plans. It receives explicit roots, relative paths, expected previous hashes and content over stdin,
refuses path escapes, symlinks and changed snapshots, and writes each file atomically. It performs no
network lookup, so an approved offline release works the same way. Callers must verify the executable
version and digest before delegating.

The `agent-dry` alias remains only for the bounded migration release. It delegates to the same Rice
Agent command implementation and is removed after known callers and approved-host cutovers are
verified. The GitHub repository rename is a coordinator step after this local migration is verified.

## Tools

| Tool | Use when |
| --- | --- |
| `check-no-dashes` | gating staged changes, a range or the tree against em and en dashes |
| `check-no-python` | CI must prove that a repository holds no Python in its tooling |
| `check-license-headers` | CI must prove that tracked sources carry the Apache-2.0 SPDX header, on request LICENSE and NOTICE too |
| `check-forbidden` | CI must keep listed strings, for example private addresses, out of a repository |
| `pre-push-fast` | a pre-push hook should check what a push changes in seconds; CI stays the gate |
| `affected-go-packages` | CI should test only the Go packages a change can affect, and everything when unsure |
| `skipped-tests` | CI should fail on a Go test that is newly skipped; it names every skip with its reason, and proves that a listed test passed in the job that runs it |
| `gosec-known` | A gosec scan should show only findings that nobody has judged yet; the reviewed list keeps a reason for each |
| `go-test-log` | CI should keep the events of `go test -json` and still print a short log that shows only failed tests |
| `npm-audit` | CI should ask the public registry about a lockfile without sending private package names |
| `rust-audit` | CI should report known vulnerabilities in Cargo.lock with osv-scanner |
| `dep-updates` | a repository should get its weekly small package updates without a bot account; it also judges such a diff before a job with write rights pushes it |
| `security-findings` | a security scan should give one list of findings instead of three reports |
| `security-issue` | findings of a scheduled scan should stay visible in one GitHub issue without a red run; private repositories only, it refuses others |
| `host-run` | running a command or script on a configured remote host (fish-safe, stdin bound) |
| `job-watch` | running and observing a long local job by name, with stop and wait bound to its original process |
| `ratchet` | keeping a change only when a measured number got better. A command fails when any part of its pipe fails; files that someone else changed meanwhile are kept |
| `pr-flow` | checking, watching and landing pull requests and workflow runs |
| `repo-state` | one compact snapshot of a repository's branch, HEAD and dirty state |
| `bao-run` | running a command with an OpenBao token that never reaches argv or output |
| `ci-deploy-key` | a repository's CI needs read-only access to another private repository; a dry run unless `--confirm` |

`rice-agent find` is the source of truth; this table is a convenience.

## Planning

Planning and tracking run in the maintainer's own Rice Observe instance, which is not public. The `rice-kb:`
identifiers in tool manifests and docs are references into that tracker; nothing here depends on them.

## Layout

| Path | Content |
| --- | --- |
| `cmd/rice-agent` | canonical Rice Agent CLI |
| `cmd/agent-dry` | temporary one-release CLI alias |
| `internal/` | registry, admission, distribution, instruction rendering and audit |
| `schemas/tool/v1` | tool manifest JSON Schema |
| `tools/<name>/` | tools: `tool.json`, entry, `test.sh` |
| `registry/wanted.json` | recurring work with evidence and no tool yet |
| `policy/dry-policy.md` | current `DRY_POLICY` section source during migration |
| `docs/` | the guide and tool contract embedded in the binary |
| `testdata/` | fixtures per package |

## Checks

```sh
git config core.hooksPath .githooks
just ci
```
