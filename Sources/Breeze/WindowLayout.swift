import AppKit
import BreezeCore
import SwiftUI

// The layout of Breeze's windows, after the macOS design guide: a vibrant sidebar with the traffic lights at its top,
// a 52 pt top bar that is also the drag zone, and the opaque content under it. Shortcuts for the main actions, shown
// as key caps and in a sheet of keys (⌘/).

// MARK: - The window

@MainActor
enum BreezeWindow {
    /// A window with a sidebar: the title bar is transparent and 52 pt tall (an empty unified toolbar makes it so), so
    /// the traffic lights sit in the sidebar's top and the whole strip drags the window.
    static func make<Root: View>(title: String, root: @autoclosure @escaping () -> Root, size: NSSize,
                                 minSize: NSSize, live: Bool = true) -> NSWindow {
        let shown = Shown()
        let hosting = NSHostingController(rootView: WhileShown(shown: shown, content: root))
        hosting.sizingOptions = []
        let window = LiveWindow(contentViewController: hosting)
        window.shown = shown
        window.animationBehavior = .documentWindow
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let toolbar = NSToolbar(identifier: "breeze.window")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(size)
        window.contentMinSize = minSize
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // Its readings are live while it is on screen (FanController.visibilityChanged).
        if live { window.identifier = FanController.liveWindow }
        shown.follow(window)
        return window
    }
}

/// A window of Breeze: its content is there before it comes on screen, not a frame after.
final class LiveWindow: NSWindow {
    fileprivate var shown: Shown?

    #if MOTION_CHECK
    // The check gives its windows the mouse without making them active.
    override var isKeyWindow: Bool { true }
    #endif

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if !isVisible {
            shown?.appear()
            contentView?.layoutSubtreeIfNeeded()
        }
        super.makeKeyAndOrderFront(sender)
    }
}

/// Whether a window is open and not in the Dock. A closed window of Breeze stays in memory to open again where it was,
/// and its views would keep redrawing every reading nobody sees: while closed or minimized it shows nothing instead.
@MainActor
final class Shown: ObservableObject {
    @Published private(set) var on = true
    private var observers: [Any] = []
    private var hiding: DispatchWorkItem?

    func appear() {
        hiding?.cancel()
        hiding = nil
        if !on { on = true }
    }

    /// Emptied only after the window has faded away: its last picture is what the system fades.
    private func disappear() {
        guard on, hiding == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.hiding = nil
            self?.on = false
        }
        hiding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func follow(_ window: NSWindow) {
        let center = NotificationCenter.default
        let update: @Sendable (Notification) -> Void = { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow else { return }
                let on = note.name != NSWindow.willCloseNotification && window.isVisible && !window.isMiniaturized
                if on { self.appear() } else { self.disappear() }
            }
        }
        observers = [NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification].map {
            center.addObserver(forName: $0, object: window, queue: .main, using: update)
        }
    }
}

struct WhileShown<Content: View>: View {
    @ObservedObject var shown: Shown
    let content: () -> Content

    var body: some View {
        if shown.on { content() } else { Color.clear }
    }
}

/// Keys a window handles itself, unless a text field is typing: arrows, Delete, Esc. Shortcuts with ⌘ go through
/// buttons with `keyboardShortcut` instead.
@MainActor
final class KeyRouter {
    private var monitor: Any?

    init(window: NSWindow, handle: @escaping (NSEvent) -> Bool) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window, window.isKeyWindow else { return event }
            if window.firstResponder is NSText { return event }
            return handle(event) ? nil : event
        }
    }
}

// MARK: - Sidebar and top bar

/// The sidebar, the top bar and the content. The sidebar is vibrant, the rest opaque; a hairline between them.
struct SidebarLayout<Sidebar: View, Bar: View, Content: View>: View {
    @ViewBuilder var sidebar: Sidebar
    @ViewBuilder var bar: Bar
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // The traffic lights.
                Color.clear.frame(height: Metrics.topBar)
                // Cut at its own edge: a scroll view reaches under the title bar, see below. Glass, so no cover here.
                VStack(alignment: .leading, spacing: 0) { sidebar }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipped()
            }
            .frame(width: Metrics.sidebarWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(MaterialBackground(material: .sidebar))
            Rectangle().fill(Palette.separator).frame(width: 0.5)
            VStack(spacing: 0) {
                HStack(spacing: 8) { bar }
                    .padding(.horizontal, 20)
                    .frame(height: Metrics.topBar)
                    // A scroll view in a window with a transparent title bar reaches under it and draws there what is
                    // scrolled away. The bar covers that: opaque, and above it for the mouse too.
                    .background(Palette.content)
                    .zIndex(1)
                // The old page and the new one in the same place while one fades into the other.
                ZStack(alignment: .top) { content }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .background(Palette.content)
        }
        .background(ThemeFade())
        .foregroundStyle(Palette.text)
        .tint(Brand.color)
        .ignoresSafeArea()
    }
}

private struct SidebarSpaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    /// Where the items of a sidebar tell the highlight their places.
    fileprivate var sidebarSpace: Namespace.ID? {
        get { self[SidebarSpaceKey.self] }
        set { self[SidebarSpaceKey.self] = newValue }
    }
}

/// The items of a sidebar with one highlight, which slides to the chosen item (nil: fades away where it is).
struct SidebarList<Page: Hashable, Content: View>: View {
    let selected: Page?
    @ViewBuilder var content: Content
    @Namespace private var space
    @State private var resting: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) { content }
            .environment(\.sidebarSpace, space)
            .background {
                if let place = selected ?? resting {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Palette.selection)
                        .matchedGeometryEffect(id: place, in: space, isSource: false)
                        .opacity(selected == nil ? 0 : 1)
                }
            }
            .animation(Motion.state, value: selected)
            .onChange(of: selected, initial: true) { _, new in
                if let new { resting = new }
            }
    }
}

/// Tells the highlight of the list where the item is.
private struct SidebarPlace<Page: Hashable>: ViewModifier {
    let page: Page
    @Environment(\.sidebarSpace) private var space

    func body(content: Content) -> some View {
        if let space { content.matchedGeometryEffect(id: page, in: space) } else { content }
    }
}

/// The name of a group in the sidebar.
struct SidebarHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One destination in the sidebar: a monoline symbol, the name and something quiet on the right. The chosen one has
/// a soft highlight, not the accent.
struct SidebarItem<Page: Hashable, Trailing: View>: View {
    /// What the item opens: the highlight finds it by this.
    let page: Page
    let symbol: String
    let title: String
    let selected: Bool
    var strong = false
    let action: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(selected ? Palette.text : Palette.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: strong || selected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
                Spacer(minLength: 4)
                trailing
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering && !selected ? Palette.hover : .clear))
            .modifier(SidebarPlace(page: page))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .animation(Motion.state, value: selected)
        .animation(Motion.state, value: title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The title of the top bar with a quiet count after it.
struct BarTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .contentTransition(.opacity)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .animation(Motion.state, value: [title, detail])
    }
}

/// The search field of the top bar: a magnifier, the query, how many found and a clear button. ⌘F focuses it, Esc
/// clears it.
struct SearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var found: Int?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.secondary)
            TextField(L("Поиск"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focus)
                .onExitCommand { text = ""; focus.wrappedValue = false }
            if !text.isEmpty {
                if let found {
                    Text(verbatim: "\(found)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                        .fadesText(found)
                        .transition(.opacity)
                }
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary)
                }
                .buttonStyle(.plain)
                .transition(.pop)
                .help(L("Очистить"))
            } else {
                KeyHint("⌘F").transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 230, height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.control))
        .animation(Motion.state, value: text.isEmpty)
    }
}

/// A small round button of the top bar with a symbol only; its name is in the tooltip with the shortcut.
struct BarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Keys

/// One line of the sheet of keys.
struct KeyLine: Identifiable {
    let keys: String
    let action: String
    var id: String { keys + action }
}

/// The sheet of keys: what each shortcut of the window does. Opens from the «?» of the top bar and with ⌘/.
struct KeySheet: View {
    let title: String
    let lines: [KeyLine]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines) { line in
                    HStack(spacing: 10) {
                        KeyHint(line.keys).frame(minWidth: 44, alignment: .leading)
                        Text(line.action)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.text)
                    }
                }
            }
        }
        .padding(14)
        .frame(minWidth: 240, alignment: .leading)
    }
}

/// The «?» of the top bar with its popover; ⌘/ opens it too.
struct KeysButton: View {
    let title: String
    let lines: [KeyLine]
    @State private var shown = false

    var body: some View {
        BarButton(symbol: "keyboard", help: L("Клавиши  ⌘/")) { shown.toggle() }
            .popover(isPresented: $shown, arrowEdge: .bottom) { KeySheet(title: title, lines: lines) }
            .background(Button("") { shown.toggle() }.keyboardShortcut("/", modifiers: .command).hidden())
    }
}

// MARK: - Empty states

/// Nothing to show: a quiet symbol, one line, and what to do.
struct EmptyState: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Palette.tertiary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .transition(.page)
    }
}

// MARK: - Symbols

extension Part {
    /// A monoline symbol for the sidebar.
    var symbol: String {
        switch self {
        case .cpuPerformance: return "cpu"
        case .cpuEfficiency: return "leaf"
        case .cpuSummary: return "sum"
        case .gpu: return "square.grid.3x3"
        case .soc: return "square.dashed.inset.filled"
        case .power: return "bolt"
        case .storage: return "internaldrive"
        case .battery: return "battery.75percent"
        case .charging: return "powerplug"
        case .wireless: return "wifi"
        case .airflow: return "wind"
        case .surface: return "hand.raised"
        case .other: return "questionmark.circle"
        }
    }
}
