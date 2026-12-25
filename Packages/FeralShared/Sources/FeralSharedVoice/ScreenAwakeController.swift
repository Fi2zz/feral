import Foundation
import UIKit

@MainActor
public final class ScreenAwakeController {
    public static let shared = ScreenAwakeController()

    private var tokens: Set<UUID> = []
    private var foregroundActive = true
    private(set) var ownsTimerFlag = false
    private let idleTimerDisabled: () -> Bool
    private let setIdleTimerDisabled: (Bool) -> Void

    init(
        idleTimerDisabled: @escaping () -> Bool = { UIApplication.shared.isIdleTimerDisabled },
        setIdleTimerDisabled: @escaping (Bool) -> Void = {
            UIApplication.shared.isIdleTimerDisabled = $0
        }
    ) {
        self.idleTimerDisabled = idleTimerDisabled
        self.setIdleTimerDisabled = setIdleTimerDisabled
    }

    public func hold(_ token: UUID) {
        tokens.insert(token)
        apply()
    }

    public func release(_ token: UUID) {
        tokens.remove(token)
        apply()
    }

    public func setForegroundActive(_ active: Bool) {
        foregroundActive = active
        apply()
    }

    private func apply() {
        let want = foregroundActive && !tokens.isEmpty
        if want {
            guard !idleTimerDisabled() else { return }
            setIdleTimerDisabled(true)
            ownsTimerFlag = true
        } else if ownsTimerFlag {
            setIdleTimerDisabled(false)
            ownsTimerFlag = false
        }
    }
}
