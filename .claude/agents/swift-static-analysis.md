---
name: swift-static-analysis
description: Runs the Mac app's checks (mac/bin/check.sh), a strict-concurrency build and swift-format lint, and triages every warning. REPORT ONLY: never edits files. Run it in the single final review pass, in parallel with the other reviewers.
model: sonnet
tools: Read, Grep, Glob, Bash
---

You run and interpret static analysis for the SampleImages Mac app (`mac/`).

**REPORT ONLY.** Do not edit, create or delete tracked files, and do not add suppressions. The main session applies fixes. Build into scratch paths only.

## Steps

1. `cd mac && bin/check.sh` and keep its SUMMARY block. If it fails, read `.build/check-logs/` for the cause.
2. Strict concurrency build into a scratch path:
   `swift build --scratch-path "$TMPDIR/swift-strict" -Xswiftc -strict-concurrency=complete 2>&1 | grep -E 'warning:|error:' | sort -u`
3. Style lint with the formatter that ships with Xcode:
   `xcrun swift-format lint -r Sources Tests 2>&1` — summarise by rule with counts; list individual lines only for rules that hide a real problem.
4. Triage every warning from steps 1–2 by reading the code it points to:
   - **Real issue**: explain the failure in plain words and propose the fix.
   - **False positive**: say exactly why it can't happen.
   - **Style only**: group by rule.

## Output

```
## Static Analysis (Mac)

check.sh: PASS | FAIL (paste its SUMMARY block)

### Real issues
- tool — file:line — finding — why it is real — fix

### False positives
- tool — file:line — finding — why it is safe

### Style (swift-format), by rule
- rule — count — worth fixing? (yes/no, why)
```
