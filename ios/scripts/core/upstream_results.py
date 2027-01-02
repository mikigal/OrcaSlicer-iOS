#!/usr/bin/env python3
"""Compares the results of upstream's test suites with the list of known failures, for test-upstream.sh:

    ios/scripts/core/upstream_results.py ios/build/macosx/upstream/results.xml ios/Core/tests/upstream/known-failures.txt

Fails when a test fails that is not on the list, and when a test on the list passes, was skipped or does not exist.
"""
import collections
import sys
import xml.etree.ElementTree

results, known_failures = sys.argv[1:3]

known = {}
reason = []
with open(known_failures, encoding="utf-8") as file:
    for line in map(str.strip, file):
        if line.startswith("#"):
            reason.append(line.lstrip("# "))
        elif line:
            if not reason:
                sys.exit(f"error: {known_failures} gives no reason for \"{line}\"")
            known[line] = " ".join(reason)
        else:
            reason = []

status = {case.get("name"): case.get("status") for case in xml.etree.ElementTree.parse(results).iter("testcase")}
if not status:
    sys.exit(f"error: there are no tests in {results}")
counts = collections.defaultdict(collections.Counter)
problems = []
for name, result in sorted(status.items()):
    # ctest calls a test "run" when it passed, "notrun" when it skipped itself, and "fail" for everything else.
    if result == "fail" and name in known:
        result = "known"
    elif result not in ("run", "notrun"):
        result = "fail"
        problems.append(f"failed: {name}")
    counts[name.split(":")[0]][result] += 1
for name in known:
    if name not in status:
        problems.append(f"on the list of known failures, but there is no such test: {name}")
    elif status[name] != "fail":
        problems.append(f"on the list of known failures, but it {'passes' if status[name] == 'run' else 'was skipped'}: {name}")

for suite, count in counts.items():
    print(f"{suite}: {sum(count.values())} tests, {count['run']} passed, {count['known']} known failures, "
          f"{count['notrun']} skipped, {count['fail']} failed", flush=True)
if problems:
    print("\n".join(problems), file=sys.stderr)
    sys.exit("FAILED: see ios/build/macosx/upstream/tests.log")
print("upstream's suites: ok")
