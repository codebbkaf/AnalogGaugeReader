Begin one Ralph iteration on the AnalogGaugeReader app (指針式儀表讀取 App).

`CLAUDE.md` at the repository root is already loaded as your project instructions. It is the
loop's real specification — the verified environment, the build and screenshot commands, the
rules, and the running record of what every earlier story established. Follow its
"Your Task" section exactly, and prefer it over anything you would
otherwise assume.

In short: read `progress.txt`, read `prd.json`, take the FIRST story with `"passes": false`
in priority order, do only that story, verify every acceptance criterion by actually
observing it pass, then update `prd.json` and append to `progress.txt` and commit.

An honest `"passes": false` with a note saying what blocked you is a success. A false
`"passes": true` is the one outcome that damages every later iteration.

This session runs non-interactively (`claude --print`): the moment you send your final
message the process exits, and anything you left running in the background is killed with it.
A background task's completion notification will never reach you. So:

- Never start a build, a test run or any other long command in the background
  (`run_in_background`, `nohup … &`, a trailing `&`). Run `xcodebuild test` in the
  FOREGROUND with a large timeout (up to 600000 ms), and if it can outlast one call, split it
  into scoped `-only-testing:` runs that each finish inside the timeout.
- Do not end your turn while waiting on anything. Only stop after you have read the run's
  verdict line (`** TEST SUCCEEDED **` or `** TEST FAILED **`), updated `prd.json` and
  `progress.txt`, and committed — or recorded in `notes` exactly why the story stays
  `"passes": false`.
- Ending with "the suite is still running, I'll check later" is not a pause; it is an
  iteration that completed nothing, and it stops the loop.

Do exactly ONE user story, then stop.
