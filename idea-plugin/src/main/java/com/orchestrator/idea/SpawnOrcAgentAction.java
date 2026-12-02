package com.orchestrator.idea;

import com.intellij.icons.AllIcons;
import com.intellij.openapi.actionSystem.ActionUpdateThread;
import com.intellij.openapi.actionSystem.AnAction;
import com.intellij.openapi.actionSystem.AnActionEvent;
import com.intellij.openapi.project.DumbAware;
import com.intellij.openapi.project.Project;
import com.intellij.openapi.ui.popup.JBPopup;
import com.intellij.openapi.ui.popup.JBPopupFactory;

import com.intellij.ui.awt.RelativePoint;

import java.awt.Component;
import java.awt.Point;
import java.awt.event.InputEvent;
import java.awt.event.MouseEvent;
import java.io.File;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * Toolbar / Tools-menu action: spawn an Orchestrator team agent (a Claude
 * Code worker) inside a new IDEA terminal tab.
 *
 * The heavy lifting is `orc adopt` (bundled with the Orchestrator macOS
 * app): it registers an external session with the running Orchestrator app
 * over the project's control socket — so the worker appears in
 * Orchestrator's Team sidebar and is reachable on the channel — then execs
 * Claude Code right here in the tab. This action only picks the agent
 * identity and types that one command into a fresh terminal tab.
 *
 * Requirements at runtime: the Orchestrator app is running and this
 * project's folder is added to it as a project (otherwise `orc adopt`
 * prints a clear error into the tab and exits).
 */
public class SpawnOrcAgentAction extends AnAction implements DumbAware {
    private static final String PLAIN_CLAUDE = "plain claude (no agent)";

    public SpawnOrcAgentAction() {
        super("New Orc Team Agent…",
              "Start an Orchestrator team agent (Claude Code) in a new terminal tab",
              AllIcons.Nodes.Plugin);
    }

    /** For {@link SpawnOrcWorktreeAgentAction}: same picker, different spawn. */
    protected SpawnOrcAgentAction(String text, String description, javax.swing.Icon icon) {
        super(text, description, icon);
    }

    /** Title of the agent picker popup. */
    protected String pickerTitle() {
        return "Spawn Orc Team Agent";
    }

    /** Called on the EDT with the picked identity (null = plain claude). */
    protected void onAgentChosen(Project project, String basePath, String agent, RelativePoint anchor) {
        spawn(project, basePath, agent);
    }

    @Override
    public ActionUpdateThread getActionUpdateThread() {
        return ActionUpdateThread.BGT;
    }

    @Override
    public void update(AnActionEvent e) {
        e.getPresentation().setEnabledAndVisible(e.getProject() != null);
    }

    @Override
    public void actionPerformed(AnActionEvent e) {
        Project project = e.getProject();
        if (project == null) return;
        String basePath = project.getBasePath();
        if (basePath == null) return;

        List<String> choices = new ArrayList<>();
        choices.add(PLAIN_CLAUDE);
        choices.addAll(listAgents(basePath));

        // Resolved once, now: the follow-up popups (the worktree action's
        // branch picker) open after async work, when the click event and
        // the data context are gone — they reuse this point so every step
        // lands in the same place.
        RelativePoint anchor = popupAnchor(e);
        JBPopup popup = JBPopupFactory.getInstance()
                .createPopupChooserBuilder(choices)
                .setTitle(pickerTitle())
                .setItemChosenCallback(choice -> onAgentChosen(project, basePath,
                        PLAIN_CLAUDE.equals(choice) ? null : choice, anchor))
                .createPopup();
        showAt(popup, anchor, project);
    }

    /**
     * Where the picker opens. showInBestPositionFor anchors to the focused
     * editor's caret, so a toolbar click opened the list wherever the caret
     * happened to be — anchor under the clicked button instead. The keyboard
     * shortcut (no mouse event) keeps the caret/best-position placement.
     */
    private static RelativePoint popupAnchor(AnActionEvent e) {
        InputEvent input = e.getInputEvent();
        if (input instanceof MouseEvent && input.getComponent() != null
                && input.getComponent().isShowing()) {
            Component button = input.getComponent();
            return new RelativePoint(button, new Point(0, button.getHeight()));
        }
        return JBPopupFactory.getInstance().guessBestPopupLocation(e.getDataContext());
    }

    /** Show at the anchor; centred in the window if its component has gone. */
    static void showAt(JBPopup popup, RelativePoint anchor, Project project) {
        if (anchor != null && anchor.getComponent() != null && anchor.getComponent().isShowing()) {
            popup.show(anchor);
        } else {
            popup.showCenteredInCurrentWindow(project);
        }
    }

    /** Agent identities = basenames of {@code <project>/.claude/agents/*.md}. */
    private static List<String> listAgents(String basePath) {
        File dir = new File(basePath, ".claude/agents");
        File[] files = dir.listFiles((d, name) -> name.endsWith(".md"));
        if (files == null) return List.of();
        List<String> names = new ArrayList<>();
        for (File f : files) {
            names.add(f.getName().substring(0, f.getName().length() - 3));
        }
        names.sort(String::compareTo);
        return names;
    }

    private static void spawn(Project project, String basePath, String agent) {
        StringBuilder cmd = new StringBuilder(shellQuote(resolveOrcBinary()));
        cmd.append(" adopt");
        if (agent != null) {
            cmd.append(" --agent ").append(shellQuote(agent));
        }

        String tabName = agent != null ? "orc: " + agent : "orc: claude";
        ReworkedTerminalTabs.open(project, basePath, tabName, cmd.toString());
    }

    /**
     * The `orc` binary bundled with the installed Orchestrator app.
     * `$ORCHESTRATOR_BIN` wins when IDEA itself was launched from a managed
     * shell; otherwise the standard install location; otherwise trust PATH.
     */
    static String resolveOrcBinary() {
        String env = System.getenv("ORCHESTRATOR_BIN");
        if (env != null && !env.isEmpty() && new File(env).canExecute()) return env;
        for (String candidate : Arrays.asList(
                "/Applications/Orchestrator.app/Contents/MacOS/orc")) {
            if (new File(candidate).canExecute()) return candidate;
        }
        return "orc";
    }

    static String shellQuote(String s) {
        return "'" + s.replace("'", "'\\''") + "'";
    }
}
