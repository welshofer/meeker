import MarkdownUI
import MeekerCore
import SwiftUI

struct DocumentStudioPresentation: Identifiable, Hashable, Sendable {
    var id: String { "\(reportId)-\(variant.id)" }
    let reportId: String
    let variant: GoogleDocVariant
}

struct DocumentStudioReaderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(MeekerAppModel.self) private var appModel

    let reportId: String
    let variant: GoogleDocVariant
    var onShareLink: (() -> Void)? = nil

    @State private var liveVariant: GoogleDocVariant
    @State private var markdown: String = ""
    @State private var html: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isExporting = false
    @State private var isSyncingToGoogle = false
    @State private var shareFileURL: URL?

    init(
        reportId: String,
        variant: GoogleDocVariant,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
        _liveVariant = State(initialValue: variant)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large)
                        Text("Loading Document...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !markdown.isEmpty {
                    documentReaderBody
                } else {
                    ContentUnavailableView {
                        Label("Document Unavailable", systemImage: "doc.richtext")
                    } description: {
                        Text(errorMessage ?? "Could not load this document.")
                    } actions: {
                        Button("Try Again") {
                            Task { await loadDocument() }
                        }
                        .buttonStyle(.borderedProminent)
                        if let url = ExternalWebURL.validated(liveVariant.docUrl) {
                            Button("Open in Google Docs") {
                                openURL(url)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .background(MeekerTheme.groupedBackground.ignoresSafeArea())
            .navigationTitle(liveVariant.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !markdown.isEmpty {
                        exportMenu
                    }
                }
            }
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .task {
                await loadDocument()
            }
        }
    }

    private var documentReaderBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard
                VStack(alignment: .leading, spacing: 14) {
                    Markdown(markdown)
                        .markdownTheme(.gitHub)
                        .textSelection(.enabled)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(MeekerTheme.cardBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                        )
                )
            }
            .padding(16)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
    }

    private var headerCard: some View {
        let tmpl = liveVariant.parsedTemplateKind
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Label(tmpl.displayName.uppercased(), systemImage: tmpl.systemImage)
                            .font(.caption2.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(MeekerTheme.cobalt)
                        if let wc = liveVariant.wordCount, wc > 0 {
                            Text("· \(wc) words")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(liveVariant.title)
                        .font(.title3.weight(.bold))
                    Text("\(liveVariant.visualThemeName) · \(liveVariant.style.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let url = ExternalWebURL.validated(liveVariant.docUrl) {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Docs", systemImage: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(MeekerTheme.cobalt)
                } else {
                    Button {
                        Task { await syncToGoogleDocs() }
                    } label: {
                        if isSyncingToGoogle {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("Save to Docs", systemImage: "icloud.and.arrow.up")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(MeekerTheme.cobalt)
                    .disabled(isSyncingToGoogle)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MeekerTheme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(MeekerTheme.cobalt.opacity(0.22), lineWidth: 1)
                )
        )
    }

    private var exportMenu: some View {
        Menu {
            Button {
                Task { await exportDocument(format: "docx") }
            } label: {
                Label("Export Word (.docx)", systemImage: "doc.fill")
            }
            .disabled(isExporting)

            Button {
                Task { await exportVectorPDF() }
            } label: {
                Label("Export Vector PDF", systemImage: "doc.richtext")
            }
            .disabled(isExporting)

            Button {
                Task { await exportDocument(format: "md") }
            } label: {
                Label("Export Markdown (.md)", systemImage: "doc.plaintext")
            }
            .disabled(isExporting)

            Divider()

            if let url = ExternalWebURL.validated(liveVariant.docUrl) {
                Button {
                    openURL(url)
                } label: {
                    Label("Open in Google Docs", systemImage: "arrow.up.right.square")
                }
            } else {
                Button {
                    Task { await syncToGoogleDocs() }
                } label: {
                    Label("Save to Google Docs", systemImage: "icloud.and.arrow.up")
                }
                .disabled(isSyncingToGoogle)
            }

            if let onShareLink {
                Divider()
                Button {
                    onShareLink()
                } label: {
                    Label("Share Web Document", systemImage: "link")
                }
            }
        } label: {
            if isExporting || isSyncingToGoogle {
                ProgressView().controlSize(.small)
            } else {
                Label("Export", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func loadDocument() async {
        isLoading = true
        errorMessage = nil
        do {
            let response = try await appModel.fetchDocumentContent(
                reportId: reportId,
                variantId: liveVariant.id
            )
            liveVariant = response.variant
            markdown = response.markdown
            html = response.html
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func exportDocument(format: String) async {
        isExporting = true
        defer { isExporting = false }
        do {
            let url = try await appModel.exportDocumentFile(
                reportId: reportId,
                title: liveVariant.title,
                format: format,
                variantId: liveVariant.id
            )
            shareFileURL = url
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Export failed: \(error.localizedDescription)")
        }
    }

    private func exportVectorPDF() async {
        guard !html.isEmpty else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let pdfURL = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: html,
                documentTitle: liveVariant.title,
                headerLabel: liveVariant.parsedTemplateKind.displayName
            )
            shareFileURL = pdfURL
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("PDF export failed: \(error.localizedDescription)")
        }
    }

    private func syncToGoogleDocs() async {
        isSyncingToGoogle = true
        defer { isSyncingToGoogle = false }
        do {
            let synced = try await appModel.syncDocumentToGoogleDocs(
                reportId: reportId,
                variantId: liveVariant.id
            )
            liveVariant = synced.variant
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Google Docs sync: \(error.localizedDescription)")
        }
    }
}
