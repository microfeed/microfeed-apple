import SwiftUI
import UIKit
import MicrofeedCore

struct FeedSearchView<Header: View>: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool
    let instanceID: String
    let isSelected: Bool
    let header: Header
    let edit: (FeedItem) -> Void
    let delete: (FeedItem) -> Void

    @State private var text = ""
    @State private var tags: [FeedTag] = []
    @State private var selectedTags: [FeedTag] = []
    @State private var loadedTags = false
    @State private var tagLoadFailed = false
    @State private var page: Page?
    @State private var manualRequest: Request?
    @State private var failedRequest: Request?

    private let pageSize = 50

    private struct Query: Equatable {
        let keyword: String
        let tags: Set<String>
        let cacheRevision: Int

        var isEmpty: Bool { keyword.isEmpty && tags.isEmpty }
    }

    private struct Request: Equatable {
        let query: Query
        let offset: Int
    }

    private struct Page {
        let query: Query
        let items: [FeedItem]
        let hasMore: Bool
    }

    private struct ResultRoute: Hashable {
        let item: FeedItem

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.item.id == rhs.item.id }
        func hash(into hasher: inout Hasher) { hasher.combine(item.id) }
    }

    // A hash opens suggestions when it starts the final term. Embedded hashes stay in the keyword.
    private var tagFragment: Range<String.Index>? {
        let start = text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        guard start < text.endIndex, text[start] == "#" else { return nil }
        return start..<text.endIndex
    }

    private var query: Query {
        let keyword = tagFragment.map { String(text[..<$0.lowerBound]) } ?? text
        return Query(keyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines),
                     tags: Set(selectedTags.map(\.id)), cacheRevision: model.cacheRevision)
    }

    var body: some View {
        let query = query
        let revision = model.cacheRevision
        let manualRequest = manualRequest
        VStack(spacing: 0) {
            header
                .contentShape(Rectangle())
                .gesture(KeyboardDismissTap { fieldFocused = false })
            searchField
            VStack(spacing: 0) {
                if !selectedTags.isEmpty { selectedTagBar }
                if let tagFragment {
                    tagSuggestions(matching: String(text[tagFragment].dropFirst()), excluding: query.tags)
                } else {
                    results(for: query)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(KeyboardDismissTap { fieldFocused = false })
        }
        .background(Brand.background)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: ResultRoute.self) { route in
            ItemDetailView(initial: route.item, edit: { edit(route.item) }, delete: { delete(route.item) }, filtersFeedTags: false)
        }
        .onChange(of: isSelected, initial: true) { fieldFocused = isSelected }
        .task(id: revision) {
            do {
                let cached = try await model.searchTags(instanceID: instanceID)
                guard !Task.isCancelled, model.activeID == instanceID, model.cacheRevision == revision else { return }
                tags = cached
                loadedTags = true
                tagLoadFailed = false
            } catch {
                guard !Task.isCancelled, model.activeID == instanceID, model.cacheRevision == revision else { return }
                tagLoadFailed = true
            }
        }
        .task(id: query) {
            guard !query.isEmpty, page?.query != query else { return }
            try? await Task.sleep(for: .milliseconds(180))
            await load(Request(query: query, offset: 0))
        }
        .task(id: manualRequest) {
            guard let manualRequest else { return }
            await load(manualRequest)
            if self.manualRequest == manualRequest { self.manualRequest = nil }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search titles, descriptions, or #tags", text: $text)
                .focused($fieldFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { fieldFocused = false }
                .accessibilityIdentifier("feedSearchField")
            if !text.isEmpty {
                Button {
                    text = ""
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Clear search text")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, text.isEmpty ? 13 : 0)
        .frame(minHeight: 44)
        .background(Brand.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var selectedTagBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(selectedTags) { tag in
                    let name = tags.first(where: { $0.id == tag.id })?.name ?? tag.name
                    Button {
                        selectedTags.removeAll { $0.id == tag.id }
                    } label: {
                        Label("#" + name, systemImage: "xmark")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Brand.tint)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Brand.tint.opacity(0.13), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove tag \(name)")
                    .accessibilityIdentifier("remove-search-tag-" + tag.id)
                }
            }.padding(.horizontal, 16)
        }.scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func tagSuggestions(matching prefix: String, excluding selection: Set<String>) -> some View {
        let suggestions = tags.filter { !selection.contains($0.id) && (prefix.isEmpty || $0.name.localizedCaseInsensitiveContains(prefix)) }
        if tagLoadFailed && !loadedTags {
            ContentUnavailableView("Tags unavailable", systemImage: "tag")
        } else if !loadedTags {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if suggestions.isEmpty {
            ContentUnavailableView("No matching tags", systemImage: "tag")
        } else {
            List(suggestions) { tag in
                Button {
                    guard let tagFragment else { return }
                    text.removeSubrange(tagFragment)
                    selectedTags.append(tag)
                } label: {
                    Label(tag.name, systemImage: "number").foregroundStyle(.primary)
                }
                .accessibilityIdentifier("suggest-search-tag-" + tag.id)
            }.listStyle(.plain).scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private func results(for query: Query) -> some View {
        if query.isEmpty {
            ContentUnavailableView("Search saved items", systemImage: "magnifyingglass",
                                   description: Text("Enter a keyword or type # to find tags."))
        } else if let page, page.query == query {
            if page.items.isEmpty {
                ContentUnavailableView.search(text: query.keyword)
            } else {
                List {
                    ForEach(page.items) { item in
                        NavigationLink(value: ResultRoute(item: item)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.displayTitle).font(.headline).lineLimit(2)
                                if !item.contentText.isEmpty {
                                    Text(item.contentText).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }.padding(.vertical, 4)
                        }
                        .accessibilityLabel(item.displayTitle)
                        .accessibilityIdentifier("search-result-" + item.id)
                    }
                    if page.hasMore {
                        let request = Request(query: query, offset: page.items.count)
                        Button(failedRequest == request ? "Retry loading more" : "Load more results") {
                            manualRequest = request
                        }.disabled(manualRequest == request)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
            }
        } else if let failedRequest, failedRequest.query == query {
            ContentUnavailableView {
                Label("Search unavailable", systemImage: "exclamationmark.circle")
            } actions: {
                Button("Try again") { manualRequest = failedRequest }.disabled(manualRequest == failedRequest)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load(_ request: Request) async {
        guard !Task.isCancelled, model.activeID == instanceID, query == request.query else { return }
        if request.offset > 0, page?.query != request.query || page?.items.count != request.offset { return }
        failedRequest = nil
        do {
            let matches = try await model.search(instanceID: instanceID, keyword: request.query.keyword, tags: request.query.tags,
                                                 offset: request.offset, limit: pageSize + 1)
            guard !Task.isCancelled, model.activeID == instanceID, query == request.query else { return }
            if request.offset > 0, page?.query != request.query || page?.items.count != request.offset { return }
            let previous = request.offset == 0 ? [] : page?.items ?? []
            page = Page(query: request.query, items: previous + matches.prefix(pageSize), hasMore: matches.count > pageSize)
        } catch {
            guard !Task.isCancelled, model.activeID == instanceID, query == request.query else { return }
            failedRequest = request
        }
    }
}

private struct KeyboardDismissTap: UIGestureRecognizerRepresentable {
    let dismiss: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        return tap
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { dismiss() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
