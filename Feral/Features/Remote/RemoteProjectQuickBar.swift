import SwiftUI

/// 会话列表页顶部的「项目」胶囊条：「项目」打开完整面板，旁边项目胶囊直接在该项目下新建会话。
struct RemoteProjectQuickBar: View {
    let store: RemoteMonitorStore
    let onOpenSession: (RemoteSession) -> Void

    @State private var showingPicker = false
    @State private var creatingProjectID: String?

    private var quickProjects: [RemoteProject] {
        Array(
            RemoteProjectOrdering.ordered(
                projects: store.projects, pinned: store.pinnedProjectIDs
            ).prefix(4)
        )
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    showingPicker = true
                } label: {
                    Label("项目", systemImage: "folder")
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .background(.secondary.opacity(0.1), in: Capsule())
                .accessibilityIdentifier("remote.projectCapsule")

                ForEach(quickProjects) { project in
                    Button {
                        open(in: project)
                    } label: {
                        Group {
                            if creatingProjectID == project.id {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(project.displayName)
                                    .font(.subheadline)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 34)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .background(.secondary.opacity(0.06), in: Capsule())
                    .disabled(creatingProjectID != nil || store.phase != .connected)
                    .accessibilityIdentifier("remote.quickProject.\(project.id)")
                }
            }
        }
        .sheet(isPresented: $showingPicker) {
            RemoteProjectPickerSheet(store: store) { created in
                showingPicker = false
                onOpenSession(created)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private func open(in project: RemoteProject) {
        guard creatingProjectID == nil, store.phase == .connected else { return }
        creatingProjectID = project.id
        _Concurrency.Task {
            let created = await store.createSession(directory: project.directory)
            await MainActor.run {
                creatingProjectID = nil
                if let created { onOpenSession(created) }
            }
        }
    }
}
