package com.orchestrator.idea;

import com.intellij.openapi.project.Project;
import com.intellij.terminal.frontend.toolwindow.TerminalToolWindowTab;
import com.intellij.terminal.frontend.toolwindow.TerminalToolWindowTabsManager;

/**
 * Opens the agent tab in IDEA's reworked terminal. Only the
 * reworked terminal runs IDEA's generic file-hyperlink filter, so
 * `src/foo.ts:19` in Claude's output is ⌘-clickable there and not in a
 * classic tab.
 *
 * The deprecated `TerminalToolWindowManager.createShellWidget` the plugin
 * used before always opened a classic tab.
 */
final class ReworkedTerminalTabs {
    private ReworkedTerminalTabs() {}

    static void open(Project project, String workingDirectory, String tabName, String command) {
        TerminalToolWindowTab tab = TerminalToolWindowTabsManager.getInstance(project)
                .createTabBuilder()
                .workingDirectory(workingDirectory)
                .tabName(tabName)
                .requestFocus(true)
                .createTab();
        tab.getView().createSendTextBuilder().shouldExecute().send(command);
    }
}
