import DistillCore
import SwiftUI

/// The window's content: the sidebar sits straight on the window colour, the page is a rounded panel beside it.
struct MainView: View {
    let model: WindowModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Group {
                switch model.page {
                case .home: Panel { HomeView(model: model) }
                case .history: HistoryView(model: model)
                }
            }
            .padding(EdgeInsets(top: Space.s2, leading: 0, bottom: Space.s2, trailing: Space.s2))
        }
        .background(Palette.base)
        .ignoresSafeArea()
    }

    /// The top 44 pt belong to the window's three buttons.
    private var sidebar: some View {
        VStack(spacing: 2) {
            SidebarButton(title: "首页", icon: "house", isCurrent: model.page == .home) { model.go(.home) }
            SidebarButton(title: "历史", icon: "clock-counter-clockwise", isCurrent: model.page == .history) { model.go(.history) }
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 44, leading: 10, bottom: Space.s2, trailing: 10))
        .frame(width: 200)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("页面")
    }
}
