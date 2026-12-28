import SwiftUI
import AppKit

final class Page: ObservableObject { static let shared = Page(); @Published var settings = false; @Published var setup = false }

/// The app window: history on the left, the chat on the right.
struct MainView: View {
    @ObservedObject var s: ChatStore
    @ObservedObject var page = Page.shared
    @ObservedObject var usage = Usage.shared
    @ObservedObject var voice = Voice.shared
    var act: PanelActions
    @State private var search = ""
    @State private var showUsage = false
    @State private var naming: Chat?
    @State private var name = ""
    @State private var removing: Chat?

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 248).background { ZStack { Theme.side; DragArea() } }
            Rectangle().fill(Theme.line).frame(width: 1)
            Group { if page.setup { ScrollView { SetupView(done: { page.setup = false; page.settings = false }).frame(maxWidth: .infinity) } } else if page.settings { ScrollView { SettingsView().frame(maxWidth: .infinity) } } else { chat } }
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
        }
        .frame(minWidth: 760, minHeight: 500).ignoresSafeArea()
        .alert("Rename chat", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") { if let c = naming { s.rename(c, name) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete this chat?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Delete", role: .destructive) { if let c = removing { s.delete(c) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It can't be brought back.") }
    }

    // MARK: sidebar
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Brand.name).font(Theme.serif(18, .medium)).foregroundStyle(Theme.text).padding(.horizontal, 10).padding(.top, 48).padding(.bottom, 10).allowsHitTesting(false)
            SideRow(on: false) { page.settings = false; page.setup = false; s.newChat() } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 20, height: 20).background(Theme.accentDeep, in: Circle())
                Text("New chat").font(Theme.sans(14, .medium)).foregroundStyle(Theme.accentDeep)
            }
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 12.5)).foregroundStyle(Theme.sub).frame(width: 20)
                TextField("", text: $search, prompt: Text("Search chats").foregroundStyle(Theme.sub)).textFieldStyle(.plain).font(Theme.sans(14))
                if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.sub) }.buttonStyle(.plain).accessibilityLabel("Clear search") }
            }.padding(.horizontal, 10).frame(height: 34)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(groups, id: \.0) { g in
                        Text(g.0).font(Theme.sans(12, .medium)).foregroundStyle(Theme.sub).padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                        ForEach(g.1) { c in
                            SideRow(on: c.id == s.chat.id && !page.settings && !page.setup) { page.settings = false; page.setup = false; s.open(c) } label: {
                                Text(c.title).font(Theme.sans(13.5)).foregroundStyle(Theme.text).lineLimit(1)
                            }
                            .contextMenu {
                                Button("Rename…") { name = c.title; naming = c }
                                Button("Delete…", role: .destructive) { removing = c }
                            }
                        }
                    }
                    if groups.isEmpty { Text(search.isEmpty ? "Your chats will show up here." : "No chats match.").font(Theme.sans(13)).foregroundStyle(Theme.sub).padding(10) }
                }
            }
            if showUsage { UsageCard().padding(.bottom, 6) }
            HStack(spacing: 0) {
                SideRow(on: showUsage) { showUsage.toggle(); usage.refresh() } label: {
                    UsageRing(used: usage.tight?.0.used); Text(usage.line).font(Theme.sans(12.5)).foregroundStyle(Theme.sub).lineLimit(1)
                }.help("Your Claude usage")
                IconButton("gearshape", "Settings", on: page.settings) { page.settings = page.setup || !page.settings; page.setup = false }
            }
        }.padding(8)
    }
    private var groups: [(String, [Chat])] {
        let q = search.lowercased(), cal = Calendar.current
        let l = q.isEmpty ? s.recent : s.recent.filter { $0.title.lowercased().contains(q) || $0.messages.contains { $0.text.lowercased().contains(q) } }
        let today = l.filter { cal.isDateInToday($0.updated) }, yes = l.filter { cal.isDateInYesterday($0.updated) }
        return [("Today", today), ("Yesterday", yes), ("Earlier", l.filter { !cal.isDateInToday($0.updated) && !cal.isDateInYesterday($0.updated) })].filter { !$0.1.isEmpty }
    }

    // MARK: chat
    @ViewBuilder private var chat: some View {
        if voice.on { VoiceStage(s: s, big: true).padding(.top, 30) }
        else if s.chat.messages.isEmpty {
            VStack(spacing: 28) {
                HStack(spacing: 14) { Mark().fill(Theme.accent).frame(width: 34, height: 34); Text(hello).font(Theme.serif(34)).foregroundStyle(Theme.text) }
                Composer(s: s, act: act).frame(maxWidth: 640)
            }.padding(.horizontal, 28).padding(.bottom, 50)
        } else {
            VStack(spacing: 0) {
                Text(s.chat.title).font(Theme.sans(13.5, .medium)).foregroundStyle(Theme.sub).lineLimit(1).allowsHitTesting(false)
                    .padding(.horizontal, 24).frame(maxWidth: .infinity, minHeight: 48).background(DragArea())
                ThreadView(s: s, act: act)
                Composer(s: s, act: act).frame(maxWidth: 720).padding(.horizontal, 16).padding(.vertical, 14)
            }
        }
    }
    private var hello: String {
        let h = Calendar.current.component(.hour, from: Date())
        return (h < 5 ? "Up late" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening") + (Brand.person.isEmpty ? "" : ", \(Brand.person)")
    }
}

struct SideRow<L: View>: View {
    let on: Bool, action: () -> Void
    @ViewBuilder var label: L
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) { label; Spacer(minLength: 0) }.padding(.horizontal, 10).frame(height: 34)
                .background(on ? Theme.pressed : hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}
