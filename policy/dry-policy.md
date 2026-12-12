<!-- DRY_POLICY_START -->
## Engineering principles (owner requirement)

Reuse, adapt, improve, reduce, recycle: the owner has built many tools, and duplicating one is the
most common waste. Details: `rice-agent guide <topic>`.

- Before building a tool, helper or new feature, check what exists: this project (zvec-grep), the
  owner's tools (`rice-agent find <intent>`) and the web (`oss-evidence`). Then choose reuse,
  extend, build or inline, and say which.
- Ask when the goal is unclear.
- DRY: one source of truth per rule, constant, schema and procedure; extend existing modules;
  share by library or `rice-agent vendor`, not copies. Build the tool first when work repeats
  3+ times or spans projects or hosts.
- Prefer the simplest sufficient diff for the task itself; fixes for discovered issues follow
  rule 7.
- Let the gates verify: local hooks and CI run diagnostics, build and tests, and failures come
  back as repairs. Optimize only on measured gains (`ratchet`).
- If your harness does not reload instructions after context compaction, re-read this kernel then.
<!-- DRY_POLICY_END -->
