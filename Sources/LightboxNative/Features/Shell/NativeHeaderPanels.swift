import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TabAssetDropDelegate: DropDelegate {
    var targetTabID: UUID
    @Binding var fileDropTargetID: UUID?
    var appState: AppState
    var activatesOnHover = true
    var onDropCompleted: () -> Void = {}

    func validateDrop(info: DropInfo) -> Bool {
        LightboxDragState.isDraggingAsset && appState.canReceiveFileDrop(on: targetTabID)
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        fileDropTargetID = targetTabID
        if activatesOnHover {
            appState.scheduleTabActivationForAssetDrag(targetTabID)
        }
    }

    func dropExited(info: DropInfo) {
        if fileDropTargetID == targetTabID {
            fileDropTargetID = nil
        }
        appState.cancelTabActivationForAssetDrag()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: currentOperation == .move ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            fileDropTargetID = nil
            appState.cancelTabActivationForAssetDrag()
            onDropCompleted()
        }
        guard validateDrop(info: info) else { return false }
        return appState.enqueueFileTransfer(
            sourceURLs: LightboxDragState.sourceURLs,
            to: targetTabID,
            operation: currentOperation
        )
    }

    private var currentOperation: FileTransferOperation {
        let eventHasOption = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        let sessionHasOption = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
        return eventHasOption || sessionHasOption ? .move : .copy
    }
}

private struct FileTransferControl: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var isPopoverPresented = false

    var progress: FileTransferProgress

    var body: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.10), lineWidth: 2)

                if progress.phase == .active {
                    Circle()
                        .trim(from: 0, to: max(0.035, progress.fractionCompleted))
                        .stroke(LightboxColorTokens.accent.opacity(0.88), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }

                Image(systemName: transferSymbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(transferColor)
                    .id(transferSymbol)
                    .transition(.workSwap(reduceMotion: reduceMotion))
            }
            .frame(width: 23, height: 23)
            .animation(WorkMotion.swap, value: transferSymbol)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: RoundedRectangle(cornerRadius: LightboxControlMetrics.cornerRadius)))
        .help(appState.fileTransferStatusText(progress))
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(appState.fileTransferStatusText(progress))
                    .font(.system(size: 12, weight: .semibold))

                if !progress.currentName.isEmpty {
                    Text(progress.currentName)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if progress.phase == .active {
                    ProgressView(value: progress.fractionCompleted)
                        .progressViewStyle(.linear)

                    Button(appState.localized(.cancel)) {
                        appState.cancelFileTransfer()
                    }
                    .font(.system(size: 11, weight: .semibold))
                } else {
                    Button(appState.localized(.close)) {
                        appState.dismissFileTransferStatus()
                        isPopoverPresented = false
                    }
                    .font(.system(size: 11, weight: .semibold))
                }
            }
            .padding(14)
            .frame(width: 238, alignment: .leading)
            .lightboxPopoverSurface()
        }
    }

    private var transferSymbol: String {
        switch progress.phase {
        case .active:
            switch progress.operation {
            case .copy: "doc.on.doc"
            case .move: "arrow.right"
            }
        case .completed:
            "checkmark"
        case .failed:
            "exclamationmark"
        case .cancelled:
            "xmark"
        }
    }

    private var transferColor: Color {
        switch progress.phase {
        case .active, .completed:
            LightboxColorTokens.accent
        case .failed:
            .red
        case .cancelled:
            .secondary
        }
    }

    private var accessibilityLabel: String {
        switch progress.phase {
        case .active:
            appState.localized(progress.operation == .copy ? .copyingFiles : .movingFiles)
        case .completed, .failed, .cancelled:
            appState.fileTransferStatusText(progress)
        }
    }

    private var accessibilityValue: String {
        var parts = ["\(min(progress.completedCount, progress.totalCount))/\(progress.totalCount)"]
        if progress.phase == .active {
            parts.append("\(Int((progress.fractionCompleted * 100).rounded()))%")
        }
        if !progress.currentName.isEmpty {
            parts.append(progress.currentName)
        }
        return parts.joined(separator: ", ")
    }
}

/// Existing secondary controls keep their data and behavior while their anchors
/// and main navigation move into AppKit.
struct NativeHeaderPanel: View {
    enum Kind { case filter, selection, transfer }
    @ObservedObject var appState: AppState
    /// Transfer progress publishes here rather than on `appState`.
    @ObservedObject private var activity: BackgroundActivityState
    var kind: Kind

    init(appState: AppState, kind: Kind) {
        self.appState = appState
        activity = appState.activity
        self.kind = kind
    }

    var body: some View {
        Group {
            switch kind {
            case .filter: AttributeFilterPanel()
            case .selection: HeaderSelectionBar(selection: appState.selection)
            case .transfer:
                if appState.showsTransferProgress, let progress = appState.fileTransferProgress { FileTransferControl(progress: progress) }
            }
        }
        .environmentObject(appState)
        .tint(LightboxColorTokens.accent)
        .accentColor(LightboxColorTokens.accent)
        .environment(\.lightboxGlassOpacity, appState.glassOpacity)
        .preferredColorScheme(appState.preferredColorScheme)
    }
}
