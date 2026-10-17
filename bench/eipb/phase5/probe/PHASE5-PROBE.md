# P5-0 VSCODIUM probe contract

## Scope and correction

Subject: VSCODIUM, not VS Code. ENCA remains frozen. No P5-1 or
long soak is authorized here. This revision corrects the earlier
unexecuted acceptance rule: emitting only N/A rows is NOT GO.
Earlier activation/command smoke tests are not benchmark evidence.

GO requires three repeatable actions, documented timestamps and
semantics, archived raw evidence, and at least one reliable complete
keypress -> request -> backend -> result -> visible chain, as requested.
Missing environment or failed execution is BLOCKED, not OUT-OF-SCOPE.
A demonstrated lack of the required supported boundaries yields
OUT-OF-SCOPE for this subject/instrumentation approach. Do not substitute
screen-recording guesses, undocumented hooks or a standalone LSP test.

## Actions

Use ONLY the runner-created scratch probe.cpp, never a user editor.
P0-A: insert foobar in order at the end of the scratch document.
P0-B: put fo at a known cursor position and triggerSuggest twice.
P0-C: replace that prefix with nov and triggerSuggest once.
The two completion scenarios are HIT_ATTEMPT and MISS_ATTEMPT:
repetition does not establish reuse; novelty does not establish a miss.
Cache and backend readiness remain UNKNOWN without direct evidence.
Editor.edit is scripted buffer editing, not physical typing.

## Wire format and clocks

Keep the parent format EIPB5|VSCODIUM|cell|metric|value.
One metric per line. Each operation has its own op/001-style cell.
Missing fields emit N/A plus a separate field-specific reason metric.
script_start_ns and script_return_ns are decimal strings from
process.hrtime.bigint in ONE extension-host clock domain. They are
invocation and promise-return observations, not keypress, input commit,
server response or paint. Nanosecond units do not imply ns accuracy.
Do not subtract clocks from different processes or sessions.
keypress_ns/request_ns/backend_ns/result_ns/visible_ns are N/A in
this public-API-only probe, with explicit reasons. No latency ranking.

## Evidence and execution

Unique output directory per run, exclusive-create raw trace, no overwrite.
Extension trace, activation marker and runner result use distinct files.
Record argv, timestamp, OS/CPU, editor/extension/backend versions,
source hashes, git HEAD, settings and scratch content. No full environment
or user files. clangd installed in the normal profile is not proof it is
available in the isolated host. Record activation separately from readiness.

Runner has a bounded timeout and kills only its own spawned process tree.
A CLI zero exit alone never passes. Validate exact operation counts,
prefix/cursor checks and trace schema. Offline mock tests are software
checks only, never raw IDE evidence. Stop at OUT-OF-SCOPE; no full matrix.
