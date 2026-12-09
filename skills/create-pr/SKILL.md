---
name: create-pr
description: Create a pull request with a detailed description when opening a new PR, running `gh pr create`, pushing a branch and opening its PR, creating the PR from an already-approved draft body, or when asked to write/draft a PR description. Produces a Summary, distinct Problem, Root Cause, and Fixes sections for bug-fix PRs, feature details for feature PRs, and Testing guidance. Not for editing an existing PR's description after the fact.
---

# Create a PR

## Title

Format: `<type>[optional scope]: <description>`.

| Type       | Purpose                        |
| ---------- | ------------------------------ |
| `feat`     | New feature                    |
| `fix`      | Bug fix                        |
| `docs`     | Documentation only             |
| `style`    | Formatting/style (no logic)    |
| `refactor` | Code refactor (no feature/fix) |
| `perf`     | Performance improvement        |
| `test`     | Add/update tests               |
| `build`    | Build system/dependencies      |
| `ci`       | CI/config changes              |
| `chore`    | Maintenance/misc               |
| `revert`   | Revert commit                  |

- Scope: the area/module the PR mainly touches (e.g. `feat(chat): ...`); omit if the change is repo-wide or scope isn't obvious.
- Description: present tense, imperative mood, under 72 characters.
- Derive type/scope from the diff gathered below, not from any single commit message — a PR's title should summarize the whole branch, not just its last commit.

## When a draft already exists

If a body was drafted or approved before this skill was loaded, don't use it as-is: check it against the title format, base branch, issue links, and body sections below. If it differs, show the corrected body and get approval again, because the user approved the old text, not the corrected one.

## Pick the base branch

Run `gh stack view --json` from the branch's worktree to see whether the branch is part of a gh-stack. It fails when the branch is not in a stack or the gh-stack extension is not installed: then use the base you would otherwise use, and ignore every stacked-branch step below.

When it succeeds, `.branches` lists the stack bottom to top and `.trunk` is the stack's base branch. The PR's base is the nearest branch below this one whose `isMerged` is false, or the trunk when there is none. Basing it on the trunk instead would pull every lower branch's commits into this PR's diff and description, which belong to those branches' own PRs.

Every unmerged branch below must already have an open PR (`gh pr view <branch> --json state`), because the stack links PRs in order. If one is missing, stop and ask the user to open the lower PRs first, bottom up.

## Gather context

1. `git log <base>..HEAD --oneline` and `git diff <base>...HEAD` — every commit and file this PR introduces.
2. If the request, issue, PR comment, or commit reference describes an observed scenario, record that scenario verbatim as the behavioral acceptance criterion. Preserve exact actors, controls, sequence, state transition, and missing outcome; do not replace it with a broader or inferred interaction.
3. For every commit or logical fix, map the evidence before writing prose:
   - **Problem**: the user-visible failure and exact reproduction flow.
   - **Root Cause**: the specific pre-change code path or missing state transition proven by the diff; do not infer a race or architectural cause without locating it.
   - **Fixes**: the implemented changes that address that root cause, including the resulting user-visible behavior and regression coverage.
   Inspect referenced commit hashes with `git show <hash>` and compare the parent version when needed; a commit subject alone is not evidence of the problem.
4. Classify the PR by its **overall intent** — the issue or goal the whole branch exists to close — never by tallying individual commit messages. A `fix:` commit that patches a bug introduced earlier in the same branch, while building a feature, is incidental cleanup, not evidence the PR is a bug fix: fold it into the Fixes section like any other change, don't let it trigger Problem/Root Cause/Fixes.
   List out the distinct, genuinely separate, intentional pieces of work the branch closes — each one a bug fix (a pre-existing issue, not one the branch itself introduced) or a feature (new capability) — not a tally of commits, and not fixup commits folded in beside the work they clean up. This list has **one or more** entries; nothing in the process below is specific to exactly two.
   - **Single**: the list has exactly one entry — a pure bug fix or pure feature. Use the single-entry body shape below.
   - **Multiple**: the list has two or more entries, in *any* combination of bug fixes and features — all fixes, all features, or a mix. Use the numbered body shape below regardless of the mix or the count: two bug fixes and zero features follows the exact same numbered structure as one fix plus one feature, or two features plus three fixes. Never let "they're all fixes" or "they're all features" become a reason to fall back to a single flat Problem/Root Cause/Fixes (or single Feature details) section — each entry still gets its own numbered section per the rule below.

## Find the issues to link

Every issue from this repository that the PR resolves must be linked so it appears under the PR's Development sidebar. Collect candidates, in this order, and stop adding once each piece of work has its issue:

1. Issue numbers in the request or conversation.
2. The branch name (e.g. `290-user-admin`, `feat/issue-290-...`).
3. `#N` references in `git log <base>..HEAD` messages.

Confirm each candidate with `gh issue view <N> --json number,title,state` (it resolves against the current repo, so a number from another repo fails or mismatches) and check the title matches the work in the diff. Never guess a number. If no issue can be identified, create the PR without a link and say so in the final report.

### Pick the reference keyword

Use the project's own convention if it states one, in this order: the repo's `CLAUDE.md`/`AGENTS.md`, `.github/pull_request_template.md`, then the bodies of the last few merged PRs (`gh pr list --state merged --limit 5 --json body`). Otherwise default to `Closes`.

- **Closing keyword** (`Closes`, `Fixes`, `Resolves`): GitHub links the issue in the Development sidebar and closes it on merge to the default branch.
- **Non-closing keyword** (e.g. `Addresses`, `Refs`): the issue stays open after merge, but GitHub does not add it to the Development sidebar and no API can. Use the project's keyword anyway and tell the user in the final report to link the issue from the sidebar if they want it there.

## Body sections, in order

1. **Summary** — concise bullet points covering the overall fixes/features. What changed, not how.
2. **Linked issues** — one `<keyword> #<N>` line per confirmed issue (keyword per "Pick the reference keyword"), directly under the Summary. Omit when no issue was identified.
3. **Problem** — bug-fix PRs only: state the exact observable symptom and reproduction flow.
4. **Root Cause** — bug-fix PRs only: identify the exact pre-change code path, missing guard, state transition, or persistence behavior responsible.
5. **Fixes** — bug-fix PRs only: explain how the code changes correct the root cause and what regression coverage was added.
   Omit entirely on a pure-feature PR.
6. **Feature details** — feature PRs only: what the feature does, its scope, user-facing behavior. Omit on a pure-fix PR.
7. **Testing** — how to verify: commands to run, and manual steps limited to the happy path — the one test per fix/feature that shows the bug no longer reproduces or the feature works as intended. Don't include manual edge-case checks.

Summary and Testing are always present; Linked issues, Problem, Root Cause, Fixes, and Feature details are included only per the rules above.

### Multiple classification: make the split explicit for the reviewer, at any count

A reviewer opening a multi-piece PR cold has no way to know it bundles several unrelated pieces of work unless the body says so up front — a Problem/Root Cause/Fixes block sitting next to Feature details (or next to another Problem/Root Cause/Fixes block) reads as one narrative, and the fact that the pieces are separable gets lost. This applies at N=2 exactly the same way it applies at N=5 — never collapse back to the single-entry shape just because there happen to be only two entries, and never special-case "two" as if it were the only multi-entry count. For any **Multiple** classification (N ≥ 2 pieces of work):

- Open the body with one line before the Summary stating it bundles N separate changes, naming N explicitly (e.g. "This PR bundles 3 separate, self-contained changes — please review each one.").
- Number every piece of work 1..N in the Summary itself, labeling each by its own kind (`1. **Feature** — ...`, `2. **Bug fix** — ...`, `3. **Bug fix** — ...`), not just as prose bullets. This looks identical whether the mix is fix+feature, all-fix, or all-feature — only the per-entry label changes.
- Give each piece of work its own top-level numbered section using that same number (`## 1. Feature: <name>`, `## 2. Bug fix: <name>`, `## 3. Bug fix: <name>`, ...), with Problem/Root Cause/Fixes nested (as `###`) under each bug-fix section and feature details under each feature section — don't let a flat Problem/Root Cause/Fixes/Feature-details section order stand in for the split, no matter how many pieces there are or whether they're all the same kind.
- In Testing, tag each step with the number(s) of the piece(s) it verifies (`Manual (1): ...`, `Manual (2): ...`, `Manual (3): ...`) so the reviewer can check off each change independently.

This numbering is the default output shape for any classification with two or more pieces of work — not an enhancement to add only if asked, and not something to abandon or simplify once N exceeds two.

## Create the PR

Write the complete Markdown body to a temporary file in the current worktree, then pass it with `--body-file`:

```bash
gh pr create --base <base-branch> --head <head-branch> \
  --title "<type>[scope]: <description>" \
  --body-file .pr-description.md
```

Create `.pr-description.md` with a file-writing tool, so Markdown headings, bullets, backticks, and actual line breaks are preserved. Remove the temporary file after the PR is created and verified. Do not pass a JSON-escaped body, a body containing literal `\\n`, or Markdown containing backticks inside a double-quoted shell argument: zsh can either preserve the escape sequences as text or execute backtick contents as command substitution.

After creation, verify the rendered body and branches:

```bash
gh pr view <number> --json title,baseRefName,headRefName,body,closingIssuesReferences
```

Confirm the output contains real line breaks and the expected Markdown sections, and that the body contains the `<keyword> #<N>` line for every issue from "Find the issues to link", before reporting the PR complete. With a closing keyword, also check that `closingIssuesReferences` lists each issue; if one is missing because the base is not the default branch, tell the user to add it from the PR's Development sidebar. Confirm the target base branch and that the branch is pushed before creating.

For a stacked branch, link the new PR into the stack by running `gh stack submit --auto` from the branch's worktree, then confirm it appears in `gh stack view --short`. `submit` reuses PRs that already exist and keeps their titles and bodies, so it does not replace the description written above.
