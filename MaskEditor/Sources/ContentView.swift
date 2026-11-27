import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var store = EditorStore()
    @State private var showFolderImporter = false
    @State private var showFileDrawer = false
    @State private var showTransferSheet = false
    @StateObject private var transfer = TransferServer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .leading) {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showFileDrawer {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showFileDrawer = false } }
                    .zIndex(1)

                sidebar
                    .frame(width: min(350, UIScreen.main.bounds.width * 0.83))
                    .frame(maxHeight: .infinity)
                    .background(.regularMaterial)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(uiColor: .separator)).frame(width: 1) }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .animation(.easeOut(duration: 0.2), value: showFileDrawer)
        .sheet(isPresented: $showTransferSheet, onDismiss: {
            transfer.stop()
            store.openLocalLibrary()
        }) {
            TransferPanel(server: transfer)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { transfer.stop() }
        }
        .fileImporter(isPresented: $showFolderImporter,
                      allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { store.selectFolder(url) }
            case .failure(let error):
                store.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog("Save changes before switching?",
                            isPresented: $store.showDirtyPrompt,
                            titleVisibility: .visible) {
            Button("Save and continue") { Task { await store.resolveSaveAndContinue() } }
            Button("Discard changes", role: .destructive) { store.resolveDiscardAndContinue() }
            Button("Cancel", role: .cancel) { store.cancelNavigation() }
        } message: {
            Text("Saving will replace the existing MASK file with the same name.")
        }
        .alert("Error", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "Unknown error")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation { showFileDrawer = false }
                    } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close file list")
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    Text(store.folderName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button { store.rescan() } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.count == 0 || store.dirty)
                    .help("Rescan folder")
                }
                // Full-width vertical actions keep the labels readable even on
                // narrow iPads. The drawer still overlays rather than resizes the canvas.
                VStack(spacing: 7) {
                    Button { showFolderImporter = true } label: {
                        Label("Open local folder", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.dirty || store.busy)

                    Button { showTransferSheet = true } label: {
                        Label("Wi-Fi file transfer", systemImage: "wifi")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.dirty || store.busy)

                    Button { store.openLocalLibrary() } label: {
                        Label("On-device library", systemImage: "ipad")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.dirty || store.busy)

                    Button { store.openSampleFiles() } label: {
                        Label("Load sample images", systemImage: "square.stack.3d.up.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.dirty || store.busy)
                }
                .controlSize(.regular)
                TextField("Search by ID or mask filename", text: $store.searchText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                HStack {
                    Text("\(store.filteredIndices.count) / \(store.count) masks")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let note = store.scanNote {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help(note)
                    }
                }
            }
            .padding(12)

            Divider()
            List {
                ForEach(store.filteredIndices, id: \.self) { index in
                    let pair = store.pairs[index]
                    Button { store.requestOpen(index) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: store.savedIDs.contains(pair.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(store.savedIDs.contains(pair.id) ? Color.green : Color.secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pair.shortTitle)
                                    .font(.system(size: 12, weight: index == store.selectedIndex ? .semibold : .regular))
                                    .lineLimit(2)
                                Text(pair.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(index == store.selectedIndex ? Color.accentColor.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
        }
        .frame(minWidth: 280)
    }

    @ViewBuilder
    private var detail: some View {
        if store.document != nil {
            VStack(spacing: 0) {
                navigationBar
                Divider()
                EditorCanvas(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Metal mask editor: draw with Apple Pencil, pan and zoom with fingers")
                Divider()
                editControls
                Divider()
                statusBar
            }
        } else {
            ContentUnavailableView {
                Label("MaskEditor", systemImage: "square.stack.3d.up.fill")
            } description: {
                Text("Transfer PNGs over Wi-Fi or open a local folder.\nOnce loaded, you can edit offline.")
            } actions: {
                HStack {
                    Button("File list") { showFileDrawer = true }
                    Button("Open folder") { showFolderImporter = true }
                        .buttonStyle(.bordered)
                    Button("Wi-Fi transfer") { showTransferSheet = true }
                        .buttonStyle(.borderedProminent)
                    Button("Load sample images") { store.openSampleFiles() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private var navigationBar: some View {
        HStack(spacing: 9) {
            Button { showFileDrawer.toggle() } label: {
                Image(systemName: "sidebar.left")
            }
            .help("File list")
            .accessibilityLabel("Open file list")
            Button { showTransferSheet = true } label: {
                Image(systemName: "wifi")
            }
            .help("Transfer files between computer and iPad")
            .accessibilityLabel("File transfer")
            .disabled(store.dirty || store.busy)

            Button { store.previous() } label: {
                Image(systemName: "chevron.left")
            }
            .help("Previous mask")
            .disabled(store.busy || store.position <= 1)
            .keyboardShortcut(.leftArrow, modifiers: [.command])

            Text("\(store.position) / \(store.count)")
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button { store.next() } label: {
                Image(systemName: "chevron.right")
            }
            .help("Next mask")
            .disabled(store.busy || store.position >= store.count)
            .keyboardShortcut(.rightArrow, modifiers: [.command])

            Divider().frame(height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(store.currentPair?.identifier ?? "")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(store.currentPair?.maskSuffix ?? "")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)

            if store.busy {
                ProgressView().controlSize(.small)
            }
            if store.dirty {
                Label("Unsaved", systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button { Task { _ = await store.save() } } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.bordered)
            .help("Save mask")
            .accessibilityLabel("Save mask")
            .disabled(!store.dirty || store.busy)
            .keyboardShortcut("s", modifiers: [.command])
            Button { Task { await store.saveAndNext() } } label: {
                Image(systemName: "arrow.right.doc.on.clipboard")
            }
            .buttonStyle(.borderedProminent)
            .help("Save and open next mask")
            .accessibilityLabel("Save and next")
            .disabled(store.busy || (store.position >= store.count && !store.dirty))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private var editControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker("Tool", selection: $store.tool) {
                    ForEach(PaintTool.allCases) { tool in
                        Label(tool.label, systemImage: tool.icon).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 255)

                Text("Size \(Int(store.brushSize)) px")
                    .font(.caption)
                    .frame(width: 95, alignment: .leading)
                Slider(value: $store.brushSize, in: 1...200, step: 1)
                    .frame(maxWidth: 230)

                Divider().frame(height: 24)
                Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!store.canUndo)
                    .keyboardShortcut("z", modifiers: [.command])
                    .help("Undo stroke")
                Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!store.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .help("Redo stroke")
                Spacer(minLength: 0)
                Button { store.canvas?.zoomBy(0.75) } label: { Image(systemName: "minus.magnifyingglass") }
                Button { store.canvas?.fitImage() } label: { Text("Fit") }
                Button { store.canvas?.zoomBy(1.5) } label: { Image(systemName: "plus.magnifyingglass") }
            }
            HStack(spacing: 12) {
                Picker("Preview", selection: $store.mode) {
                    ForEach(PreviewMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 330)

                Text("Opacity")
                    .font(.caption)
                Slider(value: $store.opacity, in: 0...1)
                    .frame(maxWidth: 180)
                    .disabled(store.mode != .overlay)

                Toggle("Grid", isOn: $store.showGrid)
                    .toggleStyle(.switch)
                    .font(.caption)
                Spacer(minLength: 0)
                Menu {
                    Toggle("Draw with finger (without Pencil)", isOn: $store.fingerDrawing)
                    Text("One-finger panning is disabled when finger drawing is enabled")
                } label: {
                    Label("Input", systemImage: "hand.draw")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var statusBar: some View {
        HStack {
            Label("Apple Pencil: paint · Fingers: pan and zoom", systemImage: "applepencil.tip")
            Spacer()
            if let document = store.document {
                Text("\(document.width) × \(document.height) px  ·  PNG 8-bit")
            }
            Text("Saving overwrites the existing MASK file")
                .foregroundStyle(.secondary)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}
