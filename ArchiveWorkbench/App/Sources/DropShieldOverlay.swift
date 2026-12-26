import SwiftUI

/// Non-hit-testing 4-state Liquid Glass Drop Shield overlay.
/// - When hovering files directly over an editable folder row, hides the full shield
///   and shows only a sleek bottom micro-pill so the luminous amber-ringed row stays clear.
/// - Read-only archive receiving plain files uses a warm amber border with helpful create guidance.
struct DropShieldOverlay: View {
    let state: DropOverlayState
    var hasStatusBar = false

    var body: some View {
        Group {
            if let plan = state.activePlan, plan.action != .reject, !state.isTabBarTarget {
                if state.hoveredFolderNodeID != nil {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textAccent)
                            Text(plan.feedback)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .floatingGlassSurface(radius: Theme.radiusLG, border: Theme.accentLine)
                        .padding(.bottom, Theme.statusBarHeight + 16)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    fullShield(for: plan)
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: 0.14), value: state.activePlan != nil)
        .animation(.easeOut(duration: 0.12), value: state.hoveredFolderNodeID)
        .allowsHitTesting(false)
    }

    private func fullShield(for plan: DropPlan) -> some View {
        let isReadOnlyRedirect = plan.action == .create && state.targetSessionID != nil
        let borderColor = isReadOnlyRedirect ? Theme.warn : Theme.accent
        let symbolColor = isReadOnlyRedirect ? Theme.warn : Theme.textAccent
        let tintColor = isReadOnlyRedirect ? Theme.warnSoft : Theme.accentSoft
        let symbol: String = {
            switch plan.action {
            case .openTabs: return plan.extractArchives ? "arrow.down.circle" : "doc.zipper"
            case .append: return "folder.badge.plus"
            case .create: return "archivebox"
            case .mixed: return "square.stack.3d.up"
            case .reject: return "nosign"
            }
        }()
        let shape = RoundedRectangle(cornerRadius: Theme.radiusLG, style: .continuous)

        return ZStack {
            shape
                .fill(tintColor.opacity(0.65))
                .glassEffect(.regular, in: shape)
                .overlay {
                    shape.strokeBorder(borderColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, hasStatusBar ? Theme.statusBarHeight + 10 : 12)

            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(symbolColor)
                    .frame(width: 56, height: 56)
                    .background(symbolColor.opacity(0.14), in: .circle)

                Text(plan.feedback)
                    .font(Theme.section)
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .floatingGlassSurface(radius: Theme.radiusLG, border: borderColor.opacity(0.5))
        }
    }
}
