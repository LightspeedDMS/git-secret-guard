# tests/project: gates on the repository itself

Tests that guard the repository, not one `lib/` context: `test_quality.sh` (shellcheck, the comment lint, the dependency rules
of `lib/` and the structure rules of `tests/`), `test_regex_portability.sh` (no regex in `hooks/`, `bin/` or `lib/` has an empty alternative,
which the Git for Windows bash cannot compile), `test_runner.sh` (how `tests/run.sh` picks files and folders, and its parallel
mode with the start order by cost), `test_cost_list.sh` (`tests/test-costs.list` names every test file once and no other), `test_ci_plan.sh` (the CI plan: docs-only detection, the file list of the docs job, the job names), `test_release_page.sh` (the rules of `.github/scripts/release-notes.sh`, the Release page of a tag, and the least-privilege shape of `release.yml`), `test_coverage_paths.sh` (`tests/coverage.awk` maps a trace to the files of a checkout in any directory, a worktree included), `test_dco.sh`,
`test_llm_gates.sh` (the LLM step: every name of `GSG_LLM_CLIS` has its discovery and execution files, functions, `llm_run_call` arms and `llm_locate_describe` entry; every `llm-*` file of `lib/core` and `lib/scan` is in its own hook list (`.sh` in `GSG_HOOK_LIBS`, the rest in `GSG_HOOK_FILES`); no function leaves an unexported locale override in front of an external tool at command position (not seen: quoted text, a tool named by path, behind `timeout` or called in a `case` arm); the repository's own `.sensitive-info-allow` parses to exactly the two literal LLM sample paths and nothing else; no jq program of the hook or `lib/` calls `contains(` or `inside(`, which some jq 1.6 builds get wrong (#143)),
`test_macos_ci.sh`, `test_mac_runner.sh` and the `test_platform*.sh` files that check the container and VM launchers of
`tests/platform/`. Four files test the test harness of `tests/support/` itself: `test_betterleaks_lookup.sh` (which betterleaks the harness
picks), `test_harness_assertions.sh` (the head, cut marker and tail of a failure message, knobs `GSG_TEST_DETAIL` and
`GSG_TEST_DETAIL_TAIL`), `test_harness_repos.sh` (`fresh_repo PREFIX` makes a new empty repository on every call, where `new_repo NAME`
reuses an existing one; no test names a `new_repo` with `$RANDOM`, two tests of one file drawing the same number shared a HEAD, #143) and `test_windows_harness_safety.sh` (the safety nets of `gitup_windows.sh`).

- **Covers:** the whole tree: `lib/`, `tests/`, `.github/`, `docs/`.
- **Helpers owned:** `hook_lists.sh` (`hk_list ROOT libs|files`, `hk_entries ROOT`: the one reader for tests/project of `GSG_HOOK_LIBS` and `GSG_HOOK_FILES`). The tests load `tests/support/lib.sh`.
- **Runs:** `tests/run.sh tests/project`.
