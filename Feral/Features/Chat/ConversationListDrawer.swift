import SwiftUI

/// 历史会话：按最近活动倒序，点一条接着聊。空会话（开了还没说话）不会出现在这里。
struct ConversationListDrawer<Content: View>: View {
    @Binding var presented: Bool
    let conversations: [ConversationSummary]
    let currentID: UUID
    let onSelect: (UUID) -> Void
    let onDelete: (UUID) -> Void
    let onStartNew: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var dragTranslation: CGFloat?
    private static var edgeWidth: CGFloat { 24 }
    private static var drawerAnimation: Animation { .easeInOut(duration: 0.25) }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width * 0.85
            let offset = ConversationDrawerGesture.panelOffset(
                presented: presented,
                translation: dragTranslation ?? 0,
                width: width
            )
            let contentOffset = ConversationDrawerGesture.contentOffset(
                panelOffset: offset,
                width: width
            )
            let cornerRadius = contentOffset > 0 ? CGFloat(28) : 0
            let scale = ConversationDrawerGesture.contentScale(contentOffset: contentOffset, width: width)
            ZStack(alignment: .leading) {
                panel(width: width)
                content()
                    .scaleEffect(scale, anchor: .leading)
                    .offset(x: contentOffset)
                    .clipShape(makeWindowCorners(radius: cornerRadius))
                    .shadow(color: .black.opacity(cornerRadius > 0 ? 0.12 : 0), radius: 16, x: -4)
                    .allowsHitTesting(!presented)
                    .accessibilityHidden(presented)
                dismissalArea(width: width)
                    .scaleEffect(scale, anchor: .leading)
                    .offset(x: contentOffset)
                    .clipShape(makeWindowCorners(radius: cornerRadius))
                if presented {
                    closingEdge(width: width)
                        .offset(x: width - Self.edgeWidth + offset)
                }
                if !presented {
                    openingEdge(width: width)
                }
            }
            .ignoresSafeArea()
            .animation(Self.drawerAnimation, value: presented)
        }
    }
    private func dismissalArea(width: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(perform: closeDrawer)
            .gesture(dragGesture(width: width))
            .allowsHitTesting(presented)
            .accessibilityElement()
            .accessibilityIdentifier("conversationDrawer.dismissalArea")
            .accessibilityLabel("关闭历史会话")
            .accessibilityAddTraits(.isButton)
            .accessibilityHidden(!presented)
    }
    private func panel(width: CGFloat) -> some View {
        NavigationStack {
            conversationList
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(Color(uiColor: .secondarySystemBackground))
        .allowsHitTesting(presented)
        .accessibilityHidden(!presented)
    }
    private func makeWindowCorners(radius: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: radius,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous
        )
    }
    private var conversationList: some View {
        List {
            if conversations.isEmpty {
                Text("还没有会话。问一句就有了。")
                    .foregroundStyle(.secondary)
            }
            ForEach(conversations) { conversation in
                row(conversation)
            }
        }
        .listStyle(.plain)
        .navigationTitle("历史会话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: closeDrawer) {
                    Image(systemName: "line.3.horizontal")
                }
                .accessibilityLabel("关闭历史会话")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onStartNew()
                    closeDrawer()
                } label: {
                    Label("新会话", systemImage: "square.and.pencil")
                }
            }
        }
    }
    private func openingEdge(width: CGFloat) -> some View {
        Color.clear
            .frame(width: Self.edgeWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(dragGesture(width: width))
    }
    private func closingEdge(width: CGFloat) -> some View {
        openingEdge(width: width)
            .accessibilityElement()
            .accessibilityIdentifier("conversationDrawer.closeEdge")
            .accessibilityLabel("关闭历史会话")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { closeDrawer() }
    }
    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged(updateDrag)
            .onEnded { value in finishDrag(value, width: width) }
    }
    private func updateDrag(_ value: DragGesture.Value) {
        guard ConversationDrawerGesture.horizontalIntent(value.translation) else { return }
        dragTranslation = value.translation.width
    }
    private func finishDrag(_ value: DragGesture.Value, width: CGFloat) {
        let target = ConversationDrawerGesture.presentedAfterDrag(
            presented: presented,
            translation: value.translation,
            predictedTranslation: value.predictedEndTranslation,
            width: width
        )
        withAnimation(Self.drawerAnimation) {
            presented = target
            dragTranslation = nil
        }
    }
    private func closeDrawer() {
        withAnimation(Self.drawerAnimation) {
            presented = false
            dragTranslation = nil
        }
    }
    private func row(_ conversation: ConversationSummary) -> some View {
        Button {
            onSelect(conversation.id)
            closeDrawer()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleColumn(conversation)
                Spacer(minLength: 8)
                trailingInfo(conversation)
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("删除", role: .destructive) {
                onDelete(conversation.id)
            }
        }
    }
    private func titleColumn(_ conversation: ConversationSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(conversation.title)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(conversation.messageCount) 条")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
    private func trailingInfo(_ conversation: ConversationSummary) -> some View {
        HStack(spacing: 6) {
            Text(conversation.timeText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if conversation.id == currentID {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}
