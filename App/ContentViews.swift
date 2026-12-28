import SwiftUI
import UIKit
import MicrofeedCore

private enum AppSheet: Identifiable {
    case instances, feedTags, randomTags, editor(FeedItem?), browser(URL)
    var id: String {
        switch self {
        case .instances: return "instances"
        case .feedTags: return "feed-tags"
        case .randomTags: return "random-tags"
        case .editor(let item): return "editor-" + (item?.id ?? "new")
        case .browser: return "browser"
        }
    }
}
private enum TagFilter { case feed, random }
private enum AppTab { case feed, search, random, settings }

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: AppSheet?
    @State private var deleting: FeedItem?
    @State private var tab: AppTab = .feed
    @State private var searchPath = NavigationPath()
    var body: some View {
        Group {
            if let error = model.startupError {
                EmptyPanel(symbol: "externaldrive.badge.exclamationmark", title: "Storage unavailable", message: error)
            } else if model.instances.isEmpty {
                ConnectView(isFirst: true)
            } else {
                TabView(selection: $tab) {
                    NavigationStack {
                        VStack(spacing: 0) {
                            instanceHeader(title: "Feed", filter: .feed)
                            FeedView(edit: beginEdit, delete: { deleting = $0 }, add: { sheet = .editor(nil) })
                        }.toolbar(.hidden, for: .navigationBar)
                    }.id("feed-" + model.activeID).tabItem { Label("Feed", systemImage: "rectangle.stack") }.tag(AppTab.feed)
                    NavigationStack(path: $searchPath) {
                        FeedSearchView(instanceID: model.activeID, isSelected: tab == .search, header: instanceHeader(title: "Search"),
                                       edit: beginEdit, delete: { deleting = $0 })
                            .toolbar(.hidden, for: .navigationBar)
                    }.id("search-" + model.activeID).tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(AppTab.search)
                    NavigationStack {
                        VStack(spacing: 0) {
                            instanceHeader(title: "Random", filter: .random)
                            RandomView(edit: beginEdit, delete: { deleting = $0 })
                        }.toolbar(.hidden, for: .navigationBar)
                    }.id("random-" + model.activeID).tabItem { Label("Random", systemImage: "dice") }.tag(AppTab.random)
                    NavigationStack {
                        VStack(spacing: 0) {
                            instanceHeader(title: "Settings")
                            SettingsView()
                        }.toolbar(.hidden, for: .navigationBar)
                    }.id("settings-" + model.activeID).tabItem { Label("Settings", systemImage: "gearshape") }.tag(AppTab.settings)
                }
                .sheet(item: $sheet) { destination in
                    switch destination {
                    case .instances: InstanceSwitcher()
                    case .feedTags: TagPicker(tags: model.tags, selected: Binding(get: { model.selectedTags }, set: { model.updateFeedTags($0) }), title: "Filter by tags", hint: "Show items with any selected tag.")
                    case .randomTags: TagPicker(tags: model.tags, selected: Binding(get: { model.randomTags }, set: { model.updateRandomTags($0) }), title: "Filter by tags", hint: "Pick random items with any selected tag. This selection is saved on this device for this instance.")
                    case .editor(let item): ItemEditor(item: item)
                    case .browser(let url): InAppBrowser(url: url).ignoresSafeArea()
                    }
                }
                .confirmationDialog("Delete this item?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                    if let item = deleting { Button("Delete item", role: .destructive) { Task { await model.delete(item) }; deleting = nil } }
                } message: { Text("\(deleting?.displayTitle ?? "This item") will be deleted from \(model.active?.name ?? "the instance"). This requires a successful online request.") }
            }
        }
        .onChange(of: tab) {
            if tab != .search, !searchPath.isEmpty { searchPath = NavigationPath() }
        }
        .alert("microfeed", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) { Button("OK") { model.notice = nil } } message: { Text(model.notice ?? "") }
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else { return .systemAction }
            sheet = .browser(url)
            return .handled
        })
    }
    private func beginEdit(_ item: FeedItem) {
        Task { if let current = await model.lookup(item.id) { sheet = .editor(current) } }
    }
    private func instanceHeader(title: String, filter: TagFilter? = nil) -> some View {
        HStack(spacing: 14) {
            if let instance = model.active {
                let name = model.channelDetails[instance.id]?.title ?? "microfeed"
                Button {
                    sheet = .instances
                } label: {
                    HStack(spacing: 9) {
                        ChannelImage(data: model.channelImages[instance.id])
                        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.isBusy)
                    .accessibilityLabel("Switch or add instance")
                    .accessibilityValue(name)
                    .accessibilityIdentifier("instanceSwitcher")
            }
            Spacer(minLength: 8)
            if let filter {
                let selection = filter == .random ? model.randomTags : model.selectedTags
                Button { sheet = filter == .random ? .randomTags : .feedTags } label: { Image(systemName: selection.isEmpty ? "tag" : "tag.fill").font(.title3).frame(width: 44, height: 44).background(Brand.surface, in: Circle()) }
                    .accessibilityLabel(selection.isEmpty ? "Filter by tags" : "Filter by tags, \(selection.count) selected")
            } else { Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
        }.padding(.horizontal, 20).frame(minHeight: 54).background(Brand.background)
    }
}

private struct ChannelIdentity: View {
    let name: String
    let domain: String
    var titleFont: Font = .subheadline.weight(.semibold)
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(titleFont).foregroundStyle(.primary).lineLimit(1)
            if domain != name {
                Text(domain).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

private struct InstanceSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    var body: some View {
        if adding { ConnectView(isFirst: false) }
        else {
            NavigationStack {
                List {
                    ForEach(model.instances) { instance in
                        Button {
                            dismiss()
                            Task { await model.select(instance) }
                        } label: {
                            HStack(spacing: 12) {
                                ChannelImage(data: model.channelImages[instance.id], size: 36)
                                ChannelIdentity(name: model.channelName(for: instance), domain: instance.name)
                                Spacer(minLength: 8)
                                if instance.id == model.activeID {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.tint).accessibilityHidden(true)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(model.isBusy)
                            .accessibilityAddTraits(instance.id == model.activeID ? .isSelected : [])
                    }
                    Button { adding = true } label: { Label("Add instance", systemImage: "plus") }.disabled(model.isBusy)
                }.navigationTitle("Your instances").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        }
    }
}

struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let isFirst: Bool
    @State private var address = ""
    @State private var error: String?
    @FocusState private var addressFocused: Bool
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 22) {
                        BrandMark(size: 70)
                        Text("microfeed").font(.system(size: 38, weight: .bold, design: .rounded))
                        if isFirst {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Your feed.\nA little closer.").font(.system(size: 34, weight: .semibold)).tracking(-0.8)
                                Text("Read, rediscover, and keep your ideas with you. Even offline.").font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.padding(.top, 35)
                    VStack(alignment: .leading, spacing: 14) {
                        Text("INSTANCE ADDRESS").font(.caption.weight(.semibold)).tracking(1.5).foregroundStyle(.secondary)
                        TextField("https://www.microfeed.org", text: $address).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                            .focused($addressFocused)
                            .task {
                                await Task.yield()
                                guard !Task.isCancelled else { return }
                                addressFocused = true
                            }
                            .padding(16).background(Brand.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary)).accessibilityIdentifier("instanceURL")
                            .onSubmit { connect() }
                        Button(action: connect) {
                            HStack { if model.isBusy { ProgressView().tint(.white) }; Text(model.isBusy ? model.phase : "Connect to microfeed").fontWeight(.semibold); if !model.isBusy { Image(systemName: "arrow.right") } }.frame(maxWidth: .infinity).padding(.vertical, 9)
                        }.buttonStyle(.borderedProminent).tint(Brand.blue).controlSize(.large).clipShape(RoundedRectangle(cornerRadius: 15)).disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy).accessibilityIdentifier("connectInstance")
                        Text("You’ll sign in securely in your browser. Your password stays with your instance.").font(.footnote).foregroundStyle(.secondary)
                        PrivacyPolicyLink().font(.footnote)
                        if let error { Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("connectionError") }
                    }
                    if AppFlavor.isDevelopment { Button("Use local beta instance") { address = "http://localhost:4323" }.font(.footnote).disabled(model.isBusy) }
                    HStack(spacing: 8) { Image(systemName: "externaldrive"); Text("Items & tags on your device. Media stays online.") }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }.padding(28).frame(maxWidth: 540, alignment: .leading).frame(maxWidth: .infinity)
            }.background(Brand.background).interactiveDismissDisabled(model.isBusy)
                .navigationTitle(isFirst ? "" : "Add instance").navigationBarTitleDisplayMode(.inline)
                .toolbar { if !isFirst { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.isBusy) } } }
        }
    }
    private func connect() {
        error = nil
        Task {
            do { try await model.connect(url: address); if !isFirst { dismiss() } }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct FeedView: View {
    @Environment(AppModel.self) private var model
    var edit: (FeedItem) -> Void
    var delete: (FeedItem) -> Void
    var add: () -> Void
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                TagSummary(tags: model.tags, selected: model.selectedTags, empty: "Latest items from all tags")
                    .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
                ConnectionBanner().padding(.horizontal, 12)
                if model.items.isEmpty {
                    EmptyPanel(symbol: model.selectedTags.isEmpty ? "tray" : "tag", title: model.selectedTags.isEmpty ? "Your feed starts here" : "No matching items", message: model.selectedTags.isEmpty ? "Sync your instance, or add your first item with the + button." : "Try choosing different tags.").frame(minHeight: 300)
                }
                ForEach(model.items) { item in
                    ItemCard(item: item, full: false, filter: .feed, edit: { edit(item) }, delete: { delete(item) })
                }
                if model.hasMoreItems { Button("Load more items") { Task { await model.loadMore() } }.frame(maxWidth: .infinity).padding() }
                Color.clear.frame(height: 70)
            }.frame(maxWidth: .infinity)
        }.background(Brand.background).navigationTitle("Feed").navigationBarTitleDisplayMode(.inline).refreshable { await model.refresh() }
            .overlay(alignment: .bottomTrailing) {
                Button(action: add) { Image(systemName: "plus").font(.system(size: 23, weight: .medium)).foregroundStyle(.white).frame(width: 58, height: 58).background(Brand.blue.gradient, in: Circle()).shadow(color: Brand.blue.opacity(0.26), radius: 12, y: 5) }
                    .padding(23).disabled(model.isBusy || !model.isOnline).accessibilityLabel("Add item").accessibilityIdentifier("addItem")
            }
    }
}

private struct TagSummary: View {
    let tags: [FeedTag]
    let selected: Set<String>
    let empty: String
    private var names: String {
        let names = tags.filter { selected.contains($0.id) }.map(\.name)
        return names.isEmpty ? "Unavailable tag" : names.joined(separator: ", ")
    }
    var body: some View {
        Group {
            if selected.isEmpty { Text(empty).foregroundStyle(.secondary) }
            else {
                Label { Text(names).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "tag").accessibilityHidden(true)
                }.foregroundStyle(Brand.tint)
            }
        }.font(.subheadline).accessibilityElement(children: .combine)
            .accessibilityLabel(selected.isEmpty ? empty : names)
    }
}

private struct ItemCard: View {
    @Environment(AppModel.self) private var model
    @State private var showingShare = false
    let item: FeedItem
    let full: Bool
    let filter: TagFilter?
    var edit: () -> Void
    var delete: () -> Void
    var onTagTap: () -> Void = {}

    private var selectedTags: Set<String> {
        filter == .random ? model.randomTags : model.selectedTags
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                HStack(spacing: 6) {
                    Text(item.displayDate).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if item.status != "published" { Text(item.status == "unpublished" ? "Draft" : "Unlisted").font(.caption2.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 3).background(.quaternary, in: Capsule()) }
                }
                Spacer(minLength: 4)
                Menu {
                    Button("Copy title", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = item.displayTitle
                    }
                    Button("Copy description", systemImage: "text.alignleft") {
                        UIPasteboard.general.string = item.contentText
                    }.disabled(item.contentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Share", systemImage: "square.and.arrow.up") {
                        showingShare = true
                    }.disabled(item.publicShareURL == nil)
                    Divider()
                    Button("Edit", systemImage: "pencil", action: edit).disabled(!model.isOnline || model.isBusy)
                    Button("Delete", systemImage: "trash", role: .destructive, action: delete).disabled(!model.isOnline || model.isBusy)
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 30, height: 26).contentShape(Rectangle())
                }.accessibilityLabel("More options for \(item.displayTitle)")
                    .popover(isPresented: $showingShare) {
                        if let url = item.publicShareURL {
                            ItemShareSheet(title: item.displayTitle, url: url)
                                .presentationCompactAdaptation(.sheet)
                        }
                    }
            }
            if full {
                Text(item.displayTitle).font(.system(size: 25, weight: .semibold)).tracking(-0.5)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityIdentifier("fullItemTitle")
                ItemBody(item: item)
            } else {
                NavigationLink {
                    ItemDetailView(initial: item, edit: edit, delete: delete)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.displayTitle).font(.title3.weight(.semibold)).foregroundStyle(.primary).lineLimit(3).multilineTextAlignment(.leading)
                        if !item.contentText.isEmpty { Text(item.contentText).font(.subheadline).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading).lineSpacing(2) }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("open-item-" + item.id).accessibilityLabel(item.displayTitle)
            }
            let itemTags = model.tags.filter { item.tagIDs.contains($0.id) }
            if !itemTags.isEmpty || attachment != nil {
                VStack(alignment: .trailing, spacing: 0) {
                    if !itemTags.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(itemTags) { tag in tagButton(tag) }
                            }
                        }
                        .defaultScrollAnchor(.trailing)
                        .scrollIndicators(.hidden)
                    }
                    if let attachment {
                        Link(destination: attachment) {
                            HStack(spacing: 7) {
                                LinkFavicon(url: attachment)
                                Text(attachment.host ?? "Open attachment").lineLimit(1).truncationMode(.middle)
                                Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).accessibilityHidden(true)
                            }
                            .font(.subheadline)
                            .padding(.leading, 10)
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("attachment-" + item.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Brand.surface)
    }

    private var attachment: URL? {
        guard let url = URL(string: item.attachmentURL),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }

    @ViewBuilder
    private func tagButton(_ tag: FeedTag) -> some View {
        let isSelected = selectedTags.contains(tag.id)
        if let filter {
            Button {
                var selection = selectedTags
                if !selection.insert(tag.id).inserted { selection.remove(tag.id) }
                switch filter {
                case .feed: model.updateFeedTags(selection)
                case .random: model.updateRandomTags(selection)
                }
                onTagTap()
            } label: {
                tagLabel(tag, isSelected: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tag.name)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("item-tag-\(item.id)-\(tag.id)")
        } else {
            tagLabel(tag, isSelected: false)
        }
    }

    private func tagLabel(_ tag: FeedTag, isSelected: Bool) -> some View {
        Text("#" + tag.name)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(isSelected ? .white : Brand.tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? Brand.blue : Brand.sky.opacity(0.09), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

private extension FeedItem {
    var publicShareURL: URL? {
        guard status == "published" || status == "unlisted",
              let url = URL(string: webURL),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    var displayDate: String {
        guard let value = datePublished ?? dateCreated else { return "" }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        return date?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }
}

private struct ItemShareSheet: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [title, url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in dismiss() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ItemDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initial: FeedItem
    var edit: () -> Void
    var delete: () -> Void
    var filtersFeedTags = true
    @State private var current: FeedItem?
    @State private var loaded = false
    var body: some View {
        ScrollView {
            if let item = current ?? (loaded ? nil : initial) {
                ItemCard(item: item, full: true, filter: filtersFeedTags ? .feed : nil, edit: edit, delete: delete, onTagTap: { dismiss() })
            } else { EmptyPanel(symbol: "trash", title: "Item removed", message: "This item is no longer in the local mirror.") }
        }.background(Brand.background).navigationTitle("Item").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .task(id: model.cacheRevision) { current = await model.lookup(initial.id); loaded = true }
    }
}

struct RandomView: View {
    @Environment(AppModel.self) private var model
    var edit: (FeedItem) -> Void
    var delete: (FeedItem) -> Void
    @State private var edges = ScrollEdges(top: true, bottom: true)
    @State private var swipeStart: ScrollEdges?
    @State private var navigating = false
    var body: some View {
        VStack(spacing: 0) {
            TagSummary(tags: model.tags, selected: model.randomTags, empty: "A random item from all tags")
                .accessibilityIdentifier("randomTagSummary")
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 12)
            if let item = model.randomItem {
                ScrollView {
                    ItemCard(item: item, full: true, filter: .random, edit: { edit(item) }, delete: { delete(item) })
                        .padding(.vertical, 5)
                }
                .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
                    ScrollEdges(top: geometry.contentOffset.y <= 2, bottom: geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 3)
                } action: { _, value in edges = value }
                .simultaneousGesture(DragGesture(minimumDistance: 50).onChanged { _ in if swipeStart == nil { swipeStart = edges } }.onEnded { value in
                    defer { swipeStart = nil }
                    if value.translation.height < -90, swipeStart?.bottom == true { next(false) }
                    else if value.translation.height > 90, swipeStart?.top == true { next(true) }
                })
                .id(item.id)
                HStack {
                    Button { next(true) } label: { Image(systemName: "chevron.up").frame(width: 42, height: 42) }.disabled(model.reviewIndex <= 0 || navigating).accessibilityLabel("Previous random item")
                    Spacer()
                    VStack(spacing: 4) { Text("CARD \(String(format: "%02d", model.reviewIndex + 1))").font(.caption.weight(.semibold)).tracking(1.5); Text("Swipe up for next · down for previous").font(.caption2).foregroundStyle(.secondary) }
                    Spacer()
                    Button { next(false) } label: { Image(systemName: "chevron.down").frame(width: 42, height: 42) }.disabled(navigating).accessibilityLabel("Next random item")
                }.padding(.horizontal, 20).padding(.vertical, 10)
            } else {
                EmptyPanel(symbol: model.randomTags.isEmpty ? "dice" : "tag", title: model.randomTags.isEmpty ? "Ready for a little discovery?" : "No matching items", message: model.randomTags.isEmpty ? "Sync some items, then revisit them one at a time, in a different order." : "Choose different tags, or sync to check for new items.")
                if model.randomTags.isEmpty { Button("Pick an item") { next(false) }.buttonStyle(.borderedProminent).tint(Brand.blue).disabled((model.stats?.items ?? 0) == 0).padding(.bottom, 28) }
            }
        }.background(Brand.background).navigationTitle("Random").navigationBarTitleDisplayMode(.inline)
            .task { if model.randomItem == nil { await model.advanceRandom() } }
    }
    private func next(_ backwards: Bool) {
        guard !navigating else { return }; navigating = true
        Task { await model.advanceRandom(backwards: backwards); navigating = false }
    }
    private struct ScrollEdges: Equatable { var top: Bool; var bottom: Bool }
}

struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model
    private var message: String {
        if !model.isOnline { return "Offline · reading your saved content" }
        if model.isBusy { return model.phase }
        return model.lastError ?? "Your connection needs a new sign-in."
    }
    var body: some View {
        if !model.isOnline || model.isBusy || model.lastError != nil || model.needsReconnect {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 9) {
                    if model.isBusy { ProgressView().controlSize(.small) } else { Image(systemName: model.isOnline ? "exclamationmark.circle" : "wifi.slash") }
                    Text(message).font(.caption)
                }.foregroundStyle(.secondary)
                if model.needsReconnect && !model.isBusy {
                    Button("Reconnect now") { Task { await model.reconnect() } }
                        .buttonStyle(.borderedProminent).tint(Brand.blue).disabled(!model.isOnline).accessibilityIdentifier("reconnectNow")
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var remove = false
    @State private var showingChannel = false
    private var lastSuccessfulSync: String {
        guard let timestamp = model.stats?.lastSync else { return "Not yet" }
        guard let date = try? Date.ISO8601FormatStyle().parse(timestamp) else { return timestamp }
        return date.formatted(date: .abbreviated, time: .standard)
    }
    var body: some View {
        Form {
            Section {
                if let instance = model.active {
                    Button { showingChannel = true } label: {
                        HStack(spacing: 14) {
                            ChannelImage(data: model.channelImages[instance.id], size: 40)
                            ChannelIdentity(name: model.channelName(for: instance), domain: instance.name, titleFont: .headline)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityHint("Shows the full channel name and description.")
                        .accessibilityIdentifier("channelDetails")
                }
                Button { Task { await model.refresh() } } label: { HStack { Label(model.isBusy ? model.phase : "Sync now", systemImage: "arrow.triangle.2.circlepath"); Spacer(); if model.isBusy { ProgressView() } } }.disabled(model.isBusy).accessibilityIdentifier("syncNow")
                LabeledContent("Last successful sync", value: lastSuccessfulSync).font(.footnote)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Last successful sync").accessibilityValue(lastSuccessfulSync)
                    .accessibilityIdentifier("lastSuccessfulSync")
                if model.needsReconnect {
                    Button("Reconnect this instance") { Task { await model.reconnect() } }
                        .disabled(model.isBusy || !model.isOnline)
                }
            } footer: { Text("Items and tags are saved on this device. Creating, editing, and deleting require an online save. Media files are not downloaded.") }
            Section("Sync details") {
                let cursorStatus = model.stats?.cursor == nil ? "Not set" : "Saved"
                LabeledContent("Items", value: "\(model.stats?.items ?? 0)").accessibilityIdentifier("cachedItemCount")
                LabeledContent("Tags", value: "\(model.stats?.tags ?? 0)").accessibilityIdentifier("cachedTagCount")
                LabeledContent("Sync cursor", value: cursorStatus)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Sync cursor").accessibilityValue(cursorStatus)
                    .accessibilityIdentifier("syncCursor")
                LabeledContent("App version", value: AppFlavor.versionLabel)
            }
            if let error = model.lastError { Section("Last issue") { Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled) } }
            Section { PrivacyPolicyLink() }
            Section { Button("Remove this instance", role: .destructive) { remove = true }.disabled(model.isBusy) }
        }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingChannel) {
                if let instance = model.active {
                    ChannelDetailsSheet(
                        name: model.channelName(for: instance),
                        domain: instance.name,
                        description: model.channelDetails[instance.id]?.description
                    )
                }
            }
            .confirmationDialog("Remove this instance?", isPresented: $remove, titleVisibility: .visible) { Button("Remove instance", role: .destructive) { Task { await model.removeInstance() } } } message: { Text("Clears its credentials, local content, and review history on this device. Content on the instance is preserved.") }
    }
}

private struct PrivacyPolicyLink: View {
    @State private var showingPolicy = false
    private static let url = URL(string: "https://www.microfeed.org/app-privacy/")!

    var body: some View {
        Button("Privacy Policy") { showingPolicy = true }
            .sheet(isPresented: $showingPolicy) {
                InAppBrowser(url: Self.url).ignoresSafeArea()
            }
    }
}

private struct ChannelDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let domain: String
    let description: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(name).font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier("fullChannelName")
                    if name != domain { Text(domain).font(.subheadline).foregroundStyle(.secondary) }
                    Text(description ?? "No channel description available.").accessibilityIdentifier("fullChannelDescription")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24).textSelection(.enabled)
            }.navigationTitle("Channel details").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}
