import SwiftUI
import MicrofeedCore

struct ItemEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem?
    @State private var title: String
    @State private var status: ItemStatus
    @State private var attachment: String
    @State private var selected: Set<String>
    @State private var editor: RichEditorController
    @State private var selectingTags = false
    @State private var linkPrompt = false
    @State private var link = ""
    @State private var error: String?
    @State private var saving = false
    @State private var lastPayload: Data?
    @State private var requestKey = UUID().uuidString
    init(item: FeedItem?) {
        self.item = item
        _title = State(initialValue: item?.title ?? "")
        _status = State(initialValue: item.flatMap { ItemStatus(rawValue: $0.status) } ?? .unpublished)
        _attachment = State(initialValue: item?.attachmentURL ?? "")
        _selected = State(initialValue: Set(item?.tagIDs ?? []))
        _editor = State(initialValue: RichEditorController(html: item?.contentHTML ?? ""))
    }
    private var publicationTarget: ItemStatus {
        item?.status == ItemStatus.published.rawValue ? .unpublished : .published
    }
    private var canSave: Bool {
        let hasTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !saving && !model.isBusy && model.isOnline && (hasTitle || title == item?.title)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title, axis: .vertical).font(.title3.weight(.medium)).lineLimit(1...4).accessibilityIdentifier("itemTitle")
                    Picker("Status", selection: $status) {
                        ForEach(ItemStatus.allCases, id: \.self) { status in
                            Text(status.rawValue.capitalized).tag(status)
                        }
                    }.pickerStyle(.menu)
                        .accessibilityLabel("Status").accessibilityValue(status.rawValue.capitalized)
                        .accessibilityIdentifier("itemStatus")
                }
                Section("Description") {
                    HStack(spacing: 8) {
                        format("bold", symbol: "bold", label: "Bold")
                        format("italic", symbol: "italic", label: "Italic")
                        format("insertUnorderedList", symbol: "list.bullet", label: "Bulleted list")
                        Button { linkPrompt = true } label: { Image(systemName: "link").frame(width: 38, height: 32) }.accessibilityLabel("Add link")
                        Spacer()
                    }.buttonStyle(.borderless)
                    RichEditor(controller: editor).frame(height: 260).accessibilityIdentifier("itemDescription")
                }
                Section {
                    TextField("https://…", text: $attachment).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("itemAttachment")
                } header: { Text("Attachment") } footer: { Text("Paste a link. File uploads are not available yet.") }
                Section {
                    Button { selectingTags = true } label: { HStack { Label("Tags", systemImage: "tag"); Spacer(); Text(selected.isEmpty ? "Choose" : "\(selected.count) selected").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) } }
                    if !selected.isEmpty { Text(model.tags.filter { selected.contains($0.id) }.map(\.name).joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary) }
                }
                if !model.isOnline { Section { Label("Connect to the internet to save. Changes are not queued.", systemImage: "wifi.slash").font(.footnote) } }
            }.navigationTitle(item == nil ? "New item" : "Edit item").navigationBarTitleDisplayMode(.inline)
                .disabled(saving)
                .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
                .interactiveDismissDisabled()
                .sheet(isPresented: $selectingTags) { TagPicker(tags: model.tags, selected: $selected, title: "Item tags") }
                .alert("Add a link", isPresented: $linkPrompt) { TextField("https://…", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled(); Button("Cancel", role: .cancel) {}; Button("Insert") { if let url = URL(string: link), ["http", "https", "mailto"].contains(url.scheme) { editor.command("createLink", value: link) }; link = "" } }
        }
    }
    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 16)
            }
            HStack(spacing: 10) {
                Button("Cancel") { dismiss() }.disabled(saving)
                Spacer(minLength: 0)
                if saving { ProgressView().controlSize(.small) }
                Button(publicationTarget == .published ? "Publish" : "Unpublish") {
                    save(as: publicationTarget)
                }.buttonStyle(.bordered).disabled(!canSave).accessibilityIdentifier("changeItemPublication")
                Button("Save") { save(as: status) }
                    .buttonStyle(.borderedProminent).tint(Brand.blue).disabled(!canSave).accessibilityIdentifier("saveItem")
            }.padding(.horizontal, 16).padding(.bottom, 8)
        }.background(.bar)
    }
    private func format(_ command: String, symbol: String, label: String) -> some View {
        Button { editor.command(command) } label: { Image(systemName: symbol).frame(width: 38, height: 32) }.accessibilityLabel(label)
    }
    private func save(as status: ItemStatus) {
        guard canSave else { return }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                let html = try await editor.html()
                let draft = ItemDraft(title: title, html: html, attachmentURL: attachment, tagIDs: selected.sorted(), originalAttachment: item?.attachment, isUpdate: item != nil, status: status)
                let payload = try draft.payload()
                if lastPayload != payload { requestKey = UUID().uuidString; lastPayload = payload }
                try await model.save(id: item?.id, draft: draft, key: requestKey)
                dismiss()
            } catch { self.error = error.localizedDescription + " If the connection was interrupted, sync to check the result before retrying." }
        }
    }
}
