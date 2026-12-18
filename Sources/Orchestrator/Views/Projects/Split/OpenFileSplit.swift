import Foundation
import SwiftUI
import OrchestratorCore

/// The checkout's open file split with `selection` (`FilesTerminalSplit`),
/// else `selection` alone. Observes the tree so opening / closing a file
/// re-renders. It wraps only the selection, inside its place: on the
/// terminal's sheet (`TerminalDetail`) or left of the ribbon
/// (`ProjectContentPane.withRibbon`), so the session tab bar, the ribbon and
/// the sheet stay where they are when a file opens.
struct OpenFileSplit<Selection: View>: View {
    /// The picked checkout's file tree; nil = no file can open here.
    let tree: FileTreeModel?
    var clearing = EdgeInsets()
    var onSheet = false
    @ViewBuilder let selection: () -> Selection

    var body: some View {
        if let tree {
            Observed(tree: tree, clearing: clearing, onSheet: onSheet, selection: selection)
        } else {
            selection()
        }
    }

    private struct Observed: View {
        @ObservedObject var tree: FileTreeModel
        let clearing: EdgeInsets
        let onSheet: Bool
        @ViewBuilder let selection: () -> Selection

        var body: some View {
            if let path = tree.selectedPath, OpenFileSplit.isFile(path) {
                FilesTerminalSplit(leftName: (path as NSString).lastPathComponent, left: { closesOnEscape in
                    FileViewer(path: path, closesOnEscape: closesOnEscape, jump: tree.editorJump,
                               showsChanges: Binding(get: { tree.diffPath == path }, set: { tree.diffPath = $0 ? path : nil }),
                               navigation: tree.codeNavigation, intelligence: tree.codeIntelligence,
                               onDismiss: { tree.selectedPath = nil })
                }, clearing: clearing, onSheet: onSheet, selection: selection)
                .environment(\.followAudioTrack) { from, to in
                    if tree.selectedPath == from { tree.selectedPath = to }
                }
            } else {
                selection()
            }
        }
    }

    /// Only files open in the viewer; a folder selection just highlights
    /// the row.
    fileprivate static func isFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }
}
