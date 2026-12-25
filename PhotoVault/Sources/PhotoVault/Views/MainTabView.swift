import SwiftUI
import UIKit
import VaultCore

enum AppTab: String, CaseIterable, Identifiable {
    case library, albums, search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return T.library
        case .albums: return T.albums
        case .search: return T.search
        }
    }

    var symbol: String {
        switch self {
        case .library: return "photo.on.rectangle"
        case .albums: return "rectangle.stack"
        case .search: return "magnifyingglass"
        }
    }

    var selectedSymbol: String {
        switch self {
        case .library: return "photo.on.rectangle.fill"
        case .albums: return "rectangle.stack.fill"
        case .search: return "magnifyingglass"
        }
    }
}

struct MainTabView: View {
    @ObservedObject var model: AppModel
    @State private var tab: AppTab = .library
    @State private var showSettings = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            if sizeClass == .regular {
                padBody
            } else {
                phoneBody
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(model: model)
        }
        .alert(T.errorTitle,
               isPresented: Binding(get: { model.errorMessage != nil },
                                    set: { if !$0 { model.errorMessage = nil } })) {
            Button(T.ok) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? T.unknownError)
        }
    }

    /// iPad: the same three screens behind a sidebar, so albums and search sit
    /// beside the library instead of replacing it. Nothing here changes what the
    /// phone draws.
    private var padBody: some View {
        NavigationSplitView {
            List(AppTab.allCases, selection: Binding(get: { tab },
                                                     set: { if let chosen = $0 { tab = chosen } })) { item in
                Label(item.title, systemImage: tab == item ? item.selectedSymbol : item.symbol)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .navigationTitle(T.appName)
        } detail: {
            switch tab {
            case .library:
                NavigationStack { LibraryView(model: model, showSettings: $showSettings) }
            case .albums:
                NavigationStack { AlbumsView(model: model) }
            case .search:
                NavigationStack { SearchView(model: model) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .overlay(alignment: .bottom) {
            if let progress = model.importProgress {
                ImportToast(progress: progress,
                            cancelling: model.cancelRequested,
                            onCancel: { model.cancelImport() })
                    .padding(.bottom, Theme.Space.m)
            }
        }
    }

    /// The phone layout, unchanged: three mounted stacks and a floating bar.
    private var phoneBody: some View {
        ZStack(alignment: .bottom) {
            // No canvas here: RootView already draws VaultBackground, and an
            // opaque canvas on top of it hid the one designed background the app
            // has.

            ZStack {
                NavigationStack {
                    LibraryView(model: model, showSettings: $showSettings)
                }
                .opacity(tab == .library ? 1 : 0)
                .allowsHitTesting(tab == .library)
                // Hidden to the eye only: VoiceOver used to walk every tab.
                .accessibilityHidden(tab != .library)

                NavigationStack {
                    AlbumsView(model: model)
                }
                .opacity(tab == .albums ? 1 : 0)
                .allowsHitTesting(tab == .albums)
                // Hidden to the eye only: VoiceOver used to walk every tab.
                .accessibilityHidden(tab != .albums)

                NavigationStack {
                    SearchView(model: model)
                }
                .opacity(tab == .search ? 1 : 0)
                .allowsHitTesting(tab == .search)
                // Hidden to the eye only: VoiceOver used to walk every tab.
                .accessibilityHidden(tab != .search)
            }

            VStack(spacing: Theme.Space.s) {
                if let progress = model.importProgress {
                    ImportToast(progress: progress,
                            cancelling: model.cancelRequested,
                            onCancel: { model.cancelImport() })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                TabBar(selection: $tab, onReselect: { _ in model.scrollLibraryToTop() })
            }
            .padding(.bottom, 4)
            // The bar floats over the grid, so it has to stay at the bottom of
            // the screen when the keyboard comes up. Without this it rides up
            // on top of the keyboard, lands in the middle of the search
            // results, and covers them.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .animation(Theme.Motion.settle, value: model.importProgress)
        }
        // A tab change has to end any search. The search field is in a stack
        // that stays mounted, so leaving the tab left the keyboard up over the
        // library and the tab bar pushed along with it.
        .onChange(of: tab) { _, _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
        }
        // The notice is drawn by each tab as a top inset inside its own
        // scroll view (see noticeInset). An overlay here sat on top of the
        // navigation bar and covered the plus and the gear.
        .animation(Theme.Motion.settle, value: model.currentNotice)
    }
}

/// A floating glass bar instead of the system tab bar: it sits over the grid,
/// the selected tab carries a soft gold capsule, and the three tabs keep their
/// own navigation state because they stay mounted.
struct TabBar: View {
    @Binding var selection: AppTab
    /// Tapping the tab that is already open puts the library back at the top,
    /// the way the system tab bar does.
    var onReselect: (AppTab) -> Void = { _ in }
    @Namespace private var pill
    /// Scaled with the text size instead of pinned at 10.5.
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 10.5

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { item in
                Button {
                    guard item != selection else {
                        Theme.Haptics.tap()
                        onReselect(item)
                        return
                    }
                    Theme.Haptics.tap()
                    withAnimation(Theme.Motion.settle) { selection = item }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item == selection ? item.selectedSymbol : item.symbol)
                            .font(.system(size: 18, weight: .regular))
                            .frame(height: 21)
                        Text(item.title)
                            .font(.system(size: labelSize, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .foregroundStyle(item == selection ? Theme.accent : Theme.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 52)
                    .background {
                        if item == selection {
                            Capsule(style: .continuous)
                                .fill(Theme.accentWash)
                                .matchedGeometryEffect(id: "tab", in: pill)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(item == selection ? [.isSelected] : [])
            }
        }
        .padding(5)
        .frame(maxWidth: 320)
        .background(GlassPill())
        .padding(.horizontal, Theme.Space.xl)
    }
}

struct ImportToast: View {
    let progress: ImportProgress
    /// Set once the cancel has been asked for: the item in hand still has to
    /// finish, so the button says so instead of looking dead.
    var cancelling: Bool = false
    var onCancel: () -> Void = {}

    private var fraction: Double {
        guard progress.total > 0 else { return 0 }
        return min(1, Double(progress.done) / Double(progress.total))
    }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            ZStack {
                Circle()
                    .stroke(Theme.hairline, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Theme.Motion.soft, value: fraction)
            }
            .frame(width: 18, height: 18)

            Text(T.importing(progress.done, progress.total))
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.ink)

            Spacer(minLength: 0)

            // Forty videos used to be unstoppable once they started.
            Button(action: onCancel) {
                Text(cancelling ? T.stopping : T.cancel)
                    .font(Theme.Text.label)
                    .foregroundStyle(cancelling ? Theme.inkTertiary : Theme.accent)
                    .lineLimit(1)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(cancelling)
            .accessibilityLabel(cancelling ? T.stopImportHint : T.cancelImport)
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(minHeight: 46)
        .frame(maxWidth: 320)
        .background(GlassPill())
        .padding(.horizontal, Theme.Space.xl)
    }
}
