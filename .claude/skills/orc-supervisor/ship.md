# Ship

How code reaches the base branch, and what happens then, is the project's: `project.md` → Branches and merging and → Release. Read both before the first step. Only the code ships this way: the docs folder is already where it belongs.

**The gate.** Before every merge into the base branch and every push (the feature, follow-up fixes, config-only changes, release commits), run the project's gate (`project.md` → Gate) on the exact commit and require its success line. Never merge or push on a failing or skipped gate, and never merge from a background script without reading the gate's result.

**What is the user's.** When the profile says a step is the user's alone (approving a merge, pushing, running the release), do everything up to it, say exactly what is ready and what they run, and stop there. `project.md` → Hard rules outrank every step below.

1. **Ready to merge**: merge the latest base branch into `feat/<feature>`, write what a merge must carry (`project.md` → Branches and merging, → Release), and run the gate until it passes. Then propose the merge the way the profile says:
   - **A pull request**: push the branch and open it. Paste the gate's summary line into the body. The body names the feature folder (`features/<feature>/` on the docs branch, `docs_info` → `branch`) and lists the decisions, the known limits and the open findings (the Open threads of its `resolved-issues.md`).
   - **A local merge**: nothing is pushed; give the user the same summary in chat.

   Set the feature's `**Status**` to `Review` and tell the user it is ready.
2. **Approval**: wait for it when the profile says the user approves merges. When the user says release (or ship), or the profile lets you merge on a passing gate, go on; fix any review comments on the branch first.
3. **Merge and release**: rerun the gate if the base branch moved since the last run, merge the way the profile says, then run the release the profile lets you run (`project.md` → Release).
4. **Live test**: when `project.md` → Test environment names one, make sure the release reaches it and test there yourself; don't ask the user to. When it says none, the last check was the slices' checks and the gate: say so.
   - Do there only what the profile says the user authorized. Declare test data in the feature folder and remove it when done. Anything else that real users depend on is not a test target; touch it only when the user asks.
   - Exercise every action the feature adds, with data marked as test data, and compare what each surface shows with what was sent. The user still handles what only a person can do there.
   - Set the feature's `**Status**` to `Done` once this last check passed (with no test environment: once it is merged and released).
5. **Patch**: you fix findings on a new branch, gated and merged like any other, then a live recheck of what the fix touched.
6. **Clean up**: remove your worktree and the feature's branch once merged, and any branch a patch used, remove declared test data, resolve the threads the live test settled, and list for the user the feature's threads still Open.

Done when the released version passed its last check and nothing from this feature is left behind: no worktrees, no branches, no test data, and no open finding that is only in chat.
