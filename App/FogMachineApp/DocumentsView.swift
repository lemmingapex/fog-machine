import FogMachine
import FogTools
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Turns pictures of pages into text that can be searched.
struct DocumentsView: View {
    @Environment(AppModel.self) private var model
    @State private var runner = JobRunner<[ScannedPage]>()
    @State private var isImporting = false
    @State private var isChoosingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if let pages = runner.result, !runner.isRunning { list(of: pages) } else { introduction }
            }
            .navigationTitle("Documents")
            .toolbar {
                ToolbarItem {
                    Menu("Add Pages", systemImage: "plus") {
                        sources
                        if runner.result != nil {
                            Divider()
                            Button("Remove All Pages", systemImage: "trash", role: .destructive) {
                                runner.clear()
                                query = ""
                            }
                        }
                    }
                    .disabled(runner.isRunning)
                }
                if let pages = runner.result, !runner.isRunning {
                    ToolbarItem { ShareLink(item: Self.text(of: pages)) }
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image], allowsMultipleSelection: true)
        {
            switch $0 {
            case .success(let files): scan(files)
            case .failure(let error): runner.problem = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $isChoosingPhotos, selection: $photos, matching: .images)
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            scan(photos)
            photos = []
        }
        .alert("Can't read the pages", isPresented: Binding(presenting: Bindable(runner).problem)) {
        } message: {
            Text(runner.problem ?? "")
        }
    }

    @ViewBuilder private var sources: some View {
        Button("Choose Files…", systemImage: "folder") { isImporting = true }
        // Not a PhotosPicker, because that doesn't work in a menu.
        Button("Choose Photos…", systemImage: "photo") { isChoosingPhotos = true }
        Button("Use Sample Pages", systemImage: "doc.on.doc", action: scanSamples)
    }

    private var introduction: some View {
        ContentUnavailableView {
            Label("Read Pages Together", systemImage: "doc.text.viewfinder")
        } description: {
            Text(
                "Turn photos of pages into text you can search. Pages are only sent to devices in your group."
            )
        } actions: {
            if runner.isRunning {
                ProgressView(value: runner.progress?.fraction ?? 0) {
                    if let progress = runner.progress {
                        Text("\(progress.finishedPieces) of \(progress.totalPieces) pages")
                    } else {
                        Text("Starting…")
                    }
                }
                .frame(maxWidth: 260)
                Button("Cancel", role: .cancel) { runner.cancel() }
            } else {
                VStack(spacing: 12) { sources }.buttonStyle(.bordered)
            }
        }
    }

    private func list(of pages: [ScannedPage]) -> some View {
        List {
            if let statistics = runner.statistics, query.isEmpty { StatisticsView(statistics: statistics) }
            ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                let matches = page.matches(query)
                if query.isEmpty || !matches.isEmpty {
                    NavigationLink {
                        PageView(page: page, query: query)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(page.name).font(.headline)
                            Text(
                                page.problem
                                    ?? (query.isEmpty ? page.lines : matches).prefix(3).joined(
                                        separator: "\n"
                                    )
                            )
                            .font(.footnote)
                            .foregroundStyle(page.problem == nil ? Color.secondary : .red)
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search the text")
    }

    private static func text(of pages: [ScannedPage]) -> String {
        pages.map { "\($0.name)\n\n\($0.lines.joined(separator: "\n"))" }.joined(separator: "\n\n\n")
    }

    // MARK: Scanning

    /// Puts new pages after the ones that are already there.
    private func addPages(
        _ scan:
            @escaping (@escaping @Sendable (JobProgress) -> Void) async throws -> (
                [ScannedPage], JobStatistics
            )
    ) {
        let earlier = runner.result ?? []
        runner.start { progress in
            let (pages, statistics) = try await scan(progress)
            return (earlier + pages, statistics)
        }
    }

    private func scan(_ files: [URL]) {
        addPages { [model] progress in
            // Files chosen by a person can only be read while access is active, also from other threads.
            let accessible = files.filter { $0.startAccessingSecurityScopedResource() }
            defer { for file in accessible { file.stopAccessingSecurityScopedResource() } }
            return try await model.scan(files.map { DocumentScanTool.Document(file: $0) }, progress)
        }
    }

    private func scan(_ photos: [PhotosPickerItem]) {
        // Photos have no names, so continue counting.
        let earlier = runner.result?.count { $0.name.hasPrefix("Photo ") } ?? 0
        addPages { [model] progress in
            // Photos are copied to files first, because a whole selection may not fit in memory.
            let folder = URL.temporaryDirectory.appending(
                path: UUID().uuidString,
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            var documents: [DocumentScanTool.Document] = []
            for (index, photo) in photos.enumerated() {
                let file = folder.appending(path: "Photo \(earlier + index + 1)")
                // An empty file is reported as unreadable, next to the photos that worked.
                let data = try? await photo.loadTransferable(type: Data.self)
                try Task.checkCancellation()
                try (data ?? Data()).write(to: file)
                documents.append(DocumentScanTool.Document(file: file))
            }
            return try await model.scan(documents, progress)
        }
    }

    private func scanSamples() {
        addPages { [model] progress in try await model.scan(await SamplePages.make(), progress) }
    }
}

extension AppModel {
    fileprivate func scan(
        _ documents: [DocumentScanTool.Document],
        _ progress: @escaping @Sendable (JobProgress) -> Void
    ) async throws -> ([ScannedPage], JobStatistics) {
        let input = DocumentScanTool.Input(documents: documents)
        let job = try await run(DocumentScanTool(), input: input, progress: progress)
        return (job.output, job.statistics)
    }
}

private struct PageView: View {
    let page: ScannedPage
    let query: String

    var body: some View {
        let matches = Set(page.matches(query))
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(page.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).background(matches.contains(line) ? Color.yellow.opacity(0.35) : .clear)
                }
                if let problem = page.problem { Text(problem).foregroundStyle(.red) }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(page.name)
    }
}
