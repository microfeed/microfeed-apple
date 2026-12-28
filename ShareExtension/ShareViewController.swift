import SwiftUI
import MicrofeedCore

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let extensionContext else { return }
        isModalInPresentation = true
        let hosting = UIHostingController(rootView: ShareComposer(context: extensionContext))
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)
    }
}

private struct ShareComposer: View {
    let context: NSExtensionContext
    private let storage = ShareStorage()
    private let credentials = KeychainCredentials()
    @State private var loading = true
    @State private var saving = false
    @State private var instances: [Instance] = []
    @State private var instanceID = ""
    @State private var link = ""
    @State private var title = ""
    @State private var description = ""
    @State private var tags: [FeedTag] = []
    @State private var selectedTags: Set<String> = []
    @State private var showingTags = false
    @State private var error: String?
    @State private var submission: (instance: String, payload: Data, key: String)?

    private var url: URL? {
        SharedPage.webURL(URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("Loading link…")
                } else if instances.isEmpty {
                    ContentUnavailableView("Connect an instance", systemImage: "person.crop.circle.badge.exclamationmark",
                                           description: Text("Open \(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "microfeed") and connect a microfeed instance to publish links."))
                } else {
                    form
                }
            }
            .navigationTitle("Publish to microfeed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close).disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().accessibilityLabel("Publishing")
                    } else {
                        Button("Publish") { Task { await publish() } }
                            .disabled(loading || url == nil || instanceID.isEmpty)
                    }
                }
            }
            .task { await load() }
            .sheet(isPresented: $showingTags) {
                TagPicker(tags: tags, selected: tagSelection, title: "Item tags",
                          hint: "Your selection is remembered for future shares to this instance.")
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                if let instance = instances.first, instances.count == 1 {
                    LabeledContent("Instance", value: instance.name)
                } else {
                    Picker("Instance", selection: Binding(get: { instanceID }, set: selectInstance)) {
                        ForEach(instances) { instance in
                            Text(instance.name).tag(instance.id)
                        }
                    }
                }
            }
            Section("Link") {
                TextField("https://…", text: $link, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...3)
                    .accessibilityIdentifier("shareLink")
                if link.isEmpty {
                    Text("Paste the original web link to publish this item.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if url == nil {
                    Text("Enter an HTTP or HTTPS link.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let url, url.query != nil || url.fragment != nil {
                    Label("Check the link for private details or access tokens after ? or #. Remove them before publishing.",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                }
            }
            Section("Title") {
                TextField(url.map(SharedPage.fallbackTitle) ?? "Title", text: $title, axis: .vertical).lineLimit(1...4)
            }
            Section("Description") {
                TextField("Description (optional)", text: $description, axis: .vertical).lineLimit(3...7)
            }
            Section {
                Button { showingTags = true } label: {
                    HStack {
                        Label("Tags", systemImage: "tag")
                        Spacer()
                        Text(selectedTags.isEmpty ? "Choose" : "\(selectedTags.count) selected")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .accessibilityIdentifier("shareTags")
                if !selectedTags.isEmpty {
                    Text(tags.filter { selectedTags.contains($0.id) }.map(\.name).joined(separator: ", "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Publish shares the full link, title, description and tags on this instance.")
            }
            if let error {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
        }
        .disabled(saving)
    }

    private func load() async {
        defer { loading = false }
        guard let destinations = storage.readDestinations(), let first = destinations.instances.first else { return }
        instances = destinations.instances
        selectInstance(instances.contains { $0.id == destinations.activeID } ? destinations.activeID : first.id)
        let page = await SharedPage.load(from: context)
        link = page.url?.absoluteString ?? ""
        title = page.title
        description = page.description
    }

    private func selectInstance(_ id: String) {
        instanceID = id
        tags = storage.tags(for: id)
        selectedTags = storage.selectedTags(for: id).intersection(tags.map(\.id))
    }

    private var tagSelection: Binding<Set<String>> {
        Binding(get: { selectedTags }, set: { selection in
            selectedTags = selection
            storage.writeSelectedTags(selection, for: instanceID)
        })
    }

    private func publish() async {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving, let url, let instance = instances.first(where: { $0.id == instanceID }) else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
            let html = text.isEmpty ? "" : "<p>\(text.htmlEscaped.replacingOccurrences(of: "\n", with: "<br>"))</p>"
            let draft = ItemDraft(title: name.isEmpty ? SharedPage.fallbackTitle(for: url) : name,
                                  html: html, attachmentURL: url.absoluteString, tagIDs: selectedTags.sorted(),
                                  status: .published)
            let payload = try draft.payload()
            let key: String
            if let submission, submission.instance == instance.id, submission.payload == payload {
                key = submission.key
            } else {
                key = UUID().uuidString
                submission = (instance.id, payload, key)
            }
            let client = APIClient(instance: instance, credentials: credentials)
            try await client.saveItem(id: nil, payload: payload, idempotencyKey: key)
            storage.markSaved(for: instance.id)
            close()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func close() {
        context.completeRequest(returningItems: nil)
    }
}
