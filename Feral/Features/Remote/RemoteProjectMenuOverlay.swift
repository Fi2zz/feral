import SwiftUI

enum RemoteProjectMenuLayout {
    static let cardWidth: CGFloat = 280

    static func cardWidth(in containerWidth: CGFloat) -> CGFloat {
        min(cardWidth, max(0, containerWidth - 32))
    }

    static func belowAnchorOrigin(
        containerWidth: CGFloat,
        anchorMaxX: CGFloat,
        anchorMaxY: CGFloat
    ) -> CGPoint {
        let width = cardWidth(in: containerWidth)
        let maxLeading = max(12, containerWidth - width - 12)
        let x = min(maxLeading, max(12, anchorMaxX - width))
        return CGPoint(x: x, y: max(12, anchorMaxY + 8))
    }
}

/// 「选择项目开始对话」浮层：可从底栏向上弹出，或从右上角新会话按钮下方弹出。
struct RemoteProjectMenuOverlay: View {
    let store: RemoteMonitorStore
    let anchorFrame: CGRect
    var showsBelowAnchor: Bool = false
    let onDismiss: () -> Void
    let onSessionCreated: (RemoteSession) -> Void
    let onNewProject: () -> Void

    @State private var creatingKey: String?
    @State private var errorMessage: String?

    private var orderedProjects: [RemoteProject] {
        RemoteProjectOrdering.ordered(
            projects: store.projects, pinned: store.pinnedProjectIDs
        )
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.08)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                    .accessibilityIdentifier("remote.projectMenuScrim")

                menuPositioned(in: proxy)
            }
        }
        .onAppear {
            guard store.projects.isEmpty else { return }
            _Concurrency.Task { await store.loadProjects() }
        }
    }

    @ViewBuilder
    private func menuPositioned(in proxy: GeometryProxy) -> some View {
        let global = proxy.frame(in: .global)
        let width = RemoteProjectMenuLayout.cardWidth(in: proxy.size.width)
        if showsBelowAnchor {
            let origin = RemoteProjectMenuLayout.belowAnchorOrigin(
                containerWidth: proxy.size.width,
                anchorMaxX: anchorFrame.maxX - global.minX,
                anchorMaxY: anchorFrame.maxY - global.minY
            )
            menuCard
                .frame(width: width)
                .shadow(color: .black.opacity(0.12), radius: 20, x: 0, y: 6)
                .offset(x: origin.x, y: origin.y)
        } else {
            let leading = max(12, anchorFrame.minX - global.minX)
            let bottomHeight = max(0, anchorFrame.minY - global.minY - 8)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                menuCard
                    .frame(width: width)
                    .shadow(color: .black.opacity(0.12), radius: 20, x: 0, y: 6)
            }
            .frame(height: bottomHeight, alignment: .bottom)
            .padding(.leading, leading)
        }
    }

    private var menuCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("选择项目开始对话")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 0) {
                    if orderedProjects.isEmpty {
                        Text("暂无项目")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(orderedProjects) { project in
                            projectRow(project)
                        }
                    }
                }
            }
            .frame(maxHeight: min(CGFloat(max(orderedProjects.count, 1)) * 54 + 8, 310))

            Divider()
                .padding(.horizontal, 28)
                .padding(.vertical, 8)

            actionRow(
                title: "新建项目",
                icon: "folder.badge.plus",
                loading: false
            ) {
                onDismiss()
                onNewProject()
            }

            actionRow(
                title: "不使用项目",
                icon: "folder.badge.minus",
                loading: creatingKey == "__none__"
            ) {
                createWithoutProject()
            }
            .disabled(creatingKey != nil || store.phase != .connected)
            .padding(.bottom, 8)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityIdentifier("remote.projectMenuCard")
        .alert("操作失败", isPresented: errorPresented) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func projectRow(_ project: RemoteProject) -> some View {
        Button {
            create(in: project)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "folder")
                    .font(.title3)
                    .frame(width: 24)
                    .foregroundStyle(.primary)
                Text(project.displayName)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if creatingKey == project.id {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creatingKey != nil || store.phase != .connected)
        .accessibilityIdentifier("remote.menuProject.\(project.id)")
    }

    private func actionRow(
        title: String, icon: String, loading: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: 24)
                    .foregroundStyle(.primary)
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if loading { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creatingKey != nil || store.phase != .connected)
    }

    private func create(in project: RemoteProject) {
        guard creatingKey == nil else { return }
        creatingKey = project.id
        _Concurrency.Task {
            let created = await store.createSession(directory: project.directory)
            await MainActor.run {
                creatingKey = nil
                if let created { finish(created) } else {
                    errorMessage = store.sessionActionError ?? "创建会话失败。"
                }
            }
        }
    }

    private func createWithoutProject() {
        guard creatingKey == nil else { return }
        creatingKey = "__none__"
        _Concurrency.Task {
            let created = await store.createSessionWithoutProject()
            await MainActor.run {
                creatingKey = nil
                if let created { finish(created) } else {
                    errorMessage = store.sessionActionError ?? "创建会话失败。"
                }
            }
        }
    }

    private func finish(_ created: RemoteSession) {
        onDismiss()
        onSessionCreated(created)
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }
}
