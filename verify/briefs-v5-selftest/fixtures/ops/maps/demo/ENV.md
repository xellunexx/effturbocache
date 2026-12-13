# ENV — demo   env_version: 3   verified at 1a2b3c4 on 2026-12-07 06:00

SYNTHETIC FIXTURE for check-brief-v5 self-test. No real project, path or service.

## Checkouts
- live / deploy checkout: D:\synthetic\demo (never a lane's <WORK>); known foreign dirty files: none
- lane worktrees: created by lane-stage.ps1 from D:\synthetic\demo at <BASE>, one per lane, never shared
- foreign paths expected in every worktree: `.devin/`

## Runtimes (pin by install folder, never by shim)
- node: D:\synthetic\nvm\installs\v22.0.0   npm: node D:\synthetic\nvm\installs\v22.0.0\node_modules\npm\bin\npm-cli.js
- PATH rule: the install folder is prepended for the test command AND its children

## Dependencies
- provisioning: junction <WORK>\node_modules -> D:\synthetic\demo\node_modules
- installs allowed: no

## Tests
- cwd: <WORK>      full command: npm test     focused: node --test <file>
- duration: full ~ 3 min (always detached via lane-run.ps1); runner stops at first failure: no
- baseline at the profile sha: 40/1; known machine-red: desktop-path: synthetic OneDrive Desktop

## Deploy (only when a brief allows it)
- command: D:\synthetic\deploy.ps1; precondition: clean deploy checkout; health: GET http://127.0.0.1:59999/health
