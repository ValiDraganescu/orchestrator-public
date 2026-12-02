package com.orchestrator.idea;

import com.intellij.execution.configurations.GeneralCommandLine;
import com.intellij.execution.process.ProcessOutput;
import com.intellij.execution.util.ExecUtil;
import com.intellij.icons.AllIcons;
import com.intellij.openapi.application.ApplicationManager;
import com.intellij.openapi.progress.ProgressIndicator;
import com.intellij.openapi.progress.Task;
import com.intellij.openapi.project.Project;
import com.intellij.openapi.ui.Messages;
import com.intellij.openapi.ui.popup.JBPopupFactory;
import com.intellij.ui.awt.RelativePoint;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Like {@link SpawnOrcAgentAction}, but the agent works in a fresh git
 * worktree instead of the project checkout.
 *
 * Flow: pick the agent → pick the branch to fork from (the checked-out
 * branch first) → `orc worktree --base <branch>` asks the running
 * Orchestrator app to create the worktree (same provisioning as its own
 * "New Worktree Claude Code Terminal…": `worktree/<slug>-<short>` branch in
 * `<project>-worktrees/`, `.mcp.json` + `.claude/` seeded) → a terminal tab
 * opens INSIDE the worktree and runs `orc adopt --forked-from <branch>`.
 *
 * The tab's working directory is the worktree on purpose: relative paths
 * Claude prints then resolve to the worktree's files, not the main
 * checkout's copies. `orc adopt` finds the project socket from the
 * worktree's main checkout, and the app stamps the worker as a worktree
 * session (branch chip + Merge &amp; Cleanup in Orchestrator's sidebar). When
 * the tab closes, the worker stays in Orchestrator as a paused session so
 * the worktree can still be merged or deleted from there.
 */
public class SpawnOrcWorktreeAgentAction extends SpawnOrcAgentAction {

    public SpawnOrcWorktreeAgentAction() {
        super("New Orc Team Agent in Worktree…",
              "Start an Orchestrator team agent (Claude Code) in a new git worktree",
              AllIcons.Vcs.Branch);
    }

    @Override
    protected String pickerTitle() {
        return "Spawn Orc Team Agent in Worktree";
    }

    @Override
    protected void onAgentChosen(Project project, String basePath, String agent, RelativePoint anchor) {
        // git runs off the EDT; the branch popup comes back on it.
        ApplicationManager.getApplication().executeOnPooledThread(() -> {
            List<String> branches = localBranches(basePath);
            ApplicationManager.getApplication().invokeLater(() -> {
                if (project.isDisposed()) return;
                if (branches.isEmpty()) {
                    Messages.showErrorDialog(project,
                            "No local branches found in " + basePath + " — is it a git repository?",
                            "Orc Worktree");
                    return;
                }
                // Same spot as the agent picker it follows.
                showAt(JBPopupFactory.getInstance()
                        .createPopupChooserBuilder(branches)
                        .setTitle("Fork Worktree From")
                        .setItemChosenCallback(base -> createAndSpawn(project, basePath, agent, base))
                        .createPopup(), anchor, project);
            });
        });
    }

    private static void createAndSpawn(Project project, String basePath, String agent, String base) {
        new Task.Backgroundable(project, "Creating Orc worktree from " + base, false) {
            private String worktreePath;
            private String installPrefix;
            private String error;

            @Override
            public void run(ProgressIndicator indicator) {
                GeneralCommandLine cmd = new GeneralCommandLine(
                        resolveOrcBinary(), "worktree",
                        "--base", base,
                        "--hint", agent != null ? agent : "claude",
                        "--cwd", basePath)
                        .withWorkDirectory(basePath)
                        .withCharset(StandardCharsets.UTF_8)
                        // Login-shell env so `git` resolves as in a terminal
                        // (a Dock-launched IDEA has a bare PATH).
                        .withParentEnvironmentType(GeneralCommandLine.ParentEnvironmentType.CONSOLE);
                try {
                    ProcessOutput out = ExecUtil.execAndGetOutput(cmd, 120_000);
                    if (out.getExitCode() != 0) {
                        String msg = out.getStderr().trim();
                        error = msg.isEmpty() ? "orc worktree exited " + out.getExitCode() : msg;
                        // An orc that predates the `worktree` subcommand falls
                        // through to its socket guard — say what is really wrong.
                        if (msg.contains("ORCHESTRATOR_SOCKET not set")) {
                            error = "The installed Orchestrator's orc (" + resolveOrcBinary()
                                    + ") has no `worktree` command — it predates this plugin. "
                                    + "Update the app (make install), then try again.";
                        }
                        return;
                    }
                    worktreePath = jsonString(out.getStdout(), "worktree_path");
                    installPrefix = jsonString(out.getStdout(), "node_install_prefix");
                    if (worktreePath == null) error = "orc worktree printed no worktree_path:\n" + out.getStdout();
                } catch (Exception e) {
                    error = "could not run orc worktree: " + e.getMessage();
                }
            }

            @Override
            public void onSuccess() {
                if (error != null) {
                    Messages.showErrorDialog(project, error, "Orc Worktree");
                    return;
                }
                StringBuilder line = new StringBuilder();
                // A fresh worktree has no node_modules — install first, as
                // the in-app worktree spawn does; Claude boots only on success.
                if (installPrefix != null) line.append(installPrefix).append(" && ");
                line.append(shellQuote(resolveOrcBinary())).append(" adopt --forked-from ").append(shellQuote(base));
                if (agent != null) line.append(" --agent ").append(shellQuote(agent));

                String leaf = worktreePath.substring(worktreePath.lastIndexOf('/') + 1);
                ReworkedTerminalTabs.open(project, worktreePath, "orc wt: " + leaf, line.toString());
            }
        }.queue();
    }

    /** Local branches, the checked-out one first; `worktree/*` throwaways excluded. */
    private static List<String> localBranches(String basePath) {
        List<String> result = new ArrayList<>();
        String current = git(basePath, "rev-parse", "--abbrev-ref", "HEAD");
        if (current != null && !current.equals("HEAD")) result.add(current);
        String all = git(basePath, "branch", "--list", "--format=%(refname:short)");
        if (all != null) {
            for (String b : all.split("\n")) {
                String name = b.trim();
                if (name.isEmpty() || name.startsWith("worktree/") || result.contains(name)) continue;
                result.add(name);
            }
        }
        return result;
    }

    private static String git(String cwd, String... args) {
        GeneralCommandLine cmd = new GeneralCommandLine("git")
                .withParameters(args)
                .withWorkDirectory(cwd)
                .withCharset(StandardCharsets.UTF_8)
                .withParentEnvironmentType(GeneralCommandLine.ParentEnvironmentType.CONSOLE);
        try {
            ProcessOutput out = ExecUtil.execAndGetOutput(cmd, 15_000);
            return out.getExitCode() == 0 ? out.getStdout().trim() : null;
        } catch (Exception e) {
            return null;
        }
    }

    /**
     * A top-level string field of `orc worktree`'s flat JSON object, or null
     * when absent / JSON null. Unescapes what Foundation's serializer emits
     * (`\/`, `\"`, `\\`) — no JSON library dependency for four flat fields.
     */
    static String jsonString(String json, String key) {
        Matcher m = Pattern.compile("\"" + Pattern.quote(key) + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"")
                .matcher(json);
        if (!m.find()) return null;
        return m.group(1).replaceAll("\\\\(.)", "$1");
    }
}
