import SwiftUI

/// Coolapk-inspired floating Liquid Glass bottom capsule:
/// [ 首页 · 我的网盘  ( 🔍 )  追剧 · 我的 ]
struct FloatingGlassBar: View {
    @Binding var selectedTab: AppTab
    var glassOpacity: Double = 0.72
    let onSearchTap: () -> Void

    @Namespace private var activePillNamespace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchHovered = false

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 6) {
                tabButton(.home)
                tabButton(.netdisk)

                searchCenterButton
                    .padding(.horizontal, 6)

                tabButton(.tracking)
                tabButton(.settings)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                // Adjustable high-contrast frost backing so text stays crisp over busy posters
                Capsule()
                    .fill(
                        (scheme == .dark
                            ? Color(red: 0.08, green: 0.09, blue: 0.13)
                            : Color.white
                        ).opacity(min(max(glassOpacity, 0), 1) * (scheme == .dark ? 0.88 : 0.94))
                    )
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(scheme == .dark ? 0.30 : 0.82),
                                Color.white.opacity(scheme == .dark ? 0.10 : 0.28)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
            )
            .shadow(
                color: Color.black.opacity(scheme == .dark ? 0.45 : 0.14),
                radius: scheme == .dark ? 28 : 22,
                y: 12
            )
        }
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let isActive = selectedTab == tab
        return Button {
            withAnimation(reduceMotion ? nil : Animation.easeInOut(duration: 0.24)) {
                selectedTab = tab
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 16, weight: isActive ? .semibold : .regular))
                    .symbolRenderingMode(.hierarchical)
                    .frame(height: 19)
                Text(tab.title)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? activeColor : inactiveColor)
            .frame(minWidth: 62)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background {
                if isActive {
                    Capsule()
                        .fill(
                            scheme == .dark
                                ? Color.white.opacity(0.14)
                                : Color.black.opacity(0.07)
                        )
                        .matchedGeometryEffect(id: "active-tab-pill", in: activePillNamespace)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.94))
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var searchCenterButton: some View {
        Button {
            onSearchTap()
        } label: {
            ZStack {
                Circle()
                    .fill(LightsOutTheme.accentGradient())
                    .frame(width: 46, height: 46)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(searchHovered ? 0.56 : 0.38), lineWidth: 0.9)
                    )
                    .shadow(
                        color: LightsOutTheme.accent.opacity(searchHovered ? 0.62 : 0.42),
                        radius: searchHovered ? 16 : 12,
                        y: searchHovered ? 6 : 4
                    )

                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
            }
            .scaleEffect(searchHovered && !reduceMotion ? 1.07 : 1.0)
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp, value: searchHovered)
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.91))
        .onHover { hovering in
            searchHovered = hovering
        }
        .help("搜索网盘资源 (⌘K)")
        .accessibilityLabel("搜索")
    }

    private var activeColor: Color {
        LightsOutTheme.accentText(for: scheme)
    }

    private var inactiveColor: Color {
        if scheme == .dark {
            return Color.white.opacity(0.68 + min(max(glassOpacity, 0), 1) * 0.20)
        }
        return Color(red: 0.16, green: 0.19, blue: 0.25).opacity(0.75 + min(max(glassOpacity, 0), 1) * 0.22)
    }
}
