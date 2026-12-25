import FeralSharedCore
import SwiftUI

/// 根页的两种模式：本地会话 / 远程电脑。
enum HomeMode: String, CaseIterable, Identifiable, Sendable {
    case chat
    case computer

    var id: String { rawValue }

    static let defaultsKey = "feral.home.mode"

    static func load(from defaults: UserDefaults = .standard) -> HomeMode {
        guard let raw = defaults.string(forKey: defaultsKey),
              let mode = HomeMode(rawValue: raw)
        else { return .chat }
        return mode
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    var label: String {
        switch self {
        case .chat: "Chat"
        case .computer: "Computer"
        }
    }

    var accessibilityID: String {
        switch self {
        case .chat: "home.mode.chat"
        case .computer: "home.mode.computer"
        }
    }
}

/// 顶部模式分段：玻璃胶囊里两段，选中项有滑动底色。
struct ModeSegmentedControl: View {
    @Binding var mode: HomeMode

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(HomeMode.allCases) { item in
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        mode = item
                    }
                } label: {
                    Text(item.label)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(mode == item ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background {
                            if mode == item {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                    .matchedGeometryEffect(id: "selectedMode", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(item.accessibilityID)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(4)
        .glassSurface(in: Capsule(), interactive: true)
        .fixedSize(horizontal: true, vertical: false)
        .animation(.snappy(duration: 0.2), value: mode)
    }
}
