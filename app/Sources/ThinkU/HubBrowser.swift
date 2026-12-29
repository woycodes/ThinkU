import SwiftUI
import ThinkUKit

/// Finds and downloads models from Hugging Face.
struct HubBrowser: View {
    @Environment(AppState.self) private var state
    @State private var opened: String?

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Cari model", text: $state.hubSearch.query, prompt: .hint("Cari nama, atau tempel alamat Hugging Face")).textFieldStyle(.plain)
                if state.isSearchingHub { ProgressView().controlSize(.small) }
                if !state.hubSearch.query.isEmpty {
                    Button { state.hubSearch.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                        .buttonStyle(.plain).accessibilityLabel("Kosongkan pencarian")
                }
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
            HStack(spacing: 8) {
                Segments(value: $state.hubSearch.sort, options: [(.trending, "Tren"), (.downloads, "Terbanyak diunduh"), (.likes, "Paling disukai")])
                Spacer(minLength: 0)
                filter("Gambar", icon: "photo", isOn: $state.hubSearch.vision).help("Hanya model yang bisa melihat gambar")
                filter("Muat di Mac ini", icon: "memorychip", isOn: $state.hubSearch.fits)
                    .help("Hanya model yang diperkirakan muat di RAM \(Format.bytes(Mac.memory))")
            }
        }
        .task(id: state.hubSearch) {
            // Wait until typing pauses.
            if !state.hubModels.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            if !Task.isCancelled { state.searchHubIfNeeded() }
        }

        if let error = state.hubError {
            VStack(spacing: 0) {
                Nothing(icon: "wifi.slash", text: error)
                Button { state.searchHub() } label: { Text("Coba lagi").small() }.buttonStyle(Ghost(filled: true, radius: 8))
            }
            .frame(maxWidth: .infinity)
        } else if state.hubModels.isEmpty, !state.isSearchingHub {
            Nothing(icon: "magnifyingglass", text: state.hubSearch.fits
                ? "Tidak ada yang cocok. Coba kata lain, atau matikan “Muat di Mac ini”." : "Tidak ada yang cocok. Coba kata lain.")
        }
        LazyVStack(spacing: 8) {
            ForEach(state.hubModels) { model in
                HubRow(model: model, isOpen: opened == model.id) { opened = opened == model.id ? nil : model.id }
                    .onAppear { if model.id == state.hubModels.last?.id { state.moreFromHub() } }
            }
        }
    }

    private func filter(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn.wrappedValue ? "checkmark" : icon).frame(width: 14)
                Text(title)
            }
            .font(.system(size: 12)).foregroundStyle(isOn.wrappedValue ? Theme.ink : Theme.muted).fixedSize()
            .padding(.horizontal, 10).frame(height: 30)
        }
        .buttonStyle(Ghost(filled: isOn.wrappedValue, radius: 9))
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }
}

private enum Mac {
    static let memory = SystemMemory.read().total
}

private struct HubRow: View {
    @Environment(AppState.self) private var state
    let model: HubModel
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(model.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            if model.gated { Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(Theme.muted).help("Pemiliknya meminta izin di Hugging Face") }
                        }
                        HStack(spacing: 5) {
                            Text(model.owner).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).padding(.trailing, 3)
                            if model.params > 0 { Badge(Format.parameters(model.params)).help("Jumlah parameter: makin banyak makin pintar, dan makin berat") }
                            if model.tools { Badge("Alat") }
                            if model.vision { Badge("Gambar") }
                        }
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 12) {
                        Label(Format.count(model.downloads), systemImage: "arrow.down.circle").help("Unduhan sebulan terakhir")
                            .frame(width: 60, alignment: .leading)
                        Label(Format.count(model.likes), systemImage: "heart").help("Suka").frame(width: 52, alignment: .leading)
                    }
                    .font(.caption).foregroundStyle(Theme.muted).labelStyle(Tight()).fixedSize()
                    size.frame(width: 104, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
            }
            .buttonStyle(Ghost(radius: 12))
            .accessibilityValue(isOpen ? "Terbuka" : "Tertutup")
            if isOpen {
                Rectangle().fill(Theme.border).frame(height: 1)
                HubSizes(model: model).padding(14)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isOpen ? Theme.line : Theme.border))
        // Opening the row asks again if this failed.
        .onAppear { if state.hubDetails[model.id] == nil { state.loadHubFiles(model.id) } }
    }

    @ViewBuilder private var size: some View {
        let detail = state.hubDetails[model.id]
        if let preview = detail?.preview(memory: Mac.memory) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(Format.file(preview.size)).fontWeight(.medium).monospacedDigit()
                    .foregroundStyle(ModelFit.of(preview.size, memory: Mac.memory) == .tooBig ? Theme.warning : Theme.ink)
                if let range = preview.range {
                    Text(Format.range(range)).font(.caption).monospacedDigit().foregroundStyle(Theme.muted)
                }
            }
            .lineLimit(1)
            .help("Ukuran unduhan yang disarankan untuk Mac ini, lalu yang terkecil sampai terbesar")
        } else if case .failed(let why) = detail {
            Text("Tidak tersedia").font(.caption).foregroundStyle(Theme.muted).help(why)
        } else {
            RoundedRectangle(cornerRadius: 4).fill(Theme.raised).frame(width: 54, height: 12).accessibilityLabel("Memuat ukuran")
        }
    }
}

private struct Tight: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

/// The sizes of one model, with the one to pick on top.
private struct HubSizes: View {
    @Environment(AppState.self) private var state
    let model: HubModel
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("Diperbarui \(day)")
                if model.contextLength > 0 { Text("Konteks sampai \(model.contextLength / 1024)k") }
                if !model.tools { Text("Tidak bisa memakai alat, hanya untuk chat").foregroundStyle(Theme.warning) }
                Spacer()
                if let page = model.page { Link("Buka di Hugging Face ↗", destination: page).foregroundStyle(Theme.ink) }
            }
            .font(.caption).foregroundStyle(Theme.muted)
            switch state.hubDetails[model.id] {
            case .files(let files): sizes(files)
            case .failed(let why):
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                    Text(why).fixedSize(horizontal: false, vertical: true)
                }
            default: ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .onAppear { state.loadHubFiles(model.id) }
    }

    private var day: String {
        guard let date = try? Date(model.updated, strategy: .iso8601.year().month().day()) else { return model.updated }
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "id")))
    }

    @ViewBuilder private func sizes(_ files: [HubFile]) -> some View {
        let best = ModelFit.suggestion(in: files, memory: Mac.memory)
        let usual = files.filter { $0 != best && ["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"].contains($0.tag.uppercased()) }
        let short = [best].compactMap { $0 } + usual
        let folds = files.count > 6 && !short.isEmpty
        let shown = folds && !showsAll ? short : [best].compactMap { $0 } + files.filter { $0 != best }
        VStack(spacing: 2) {
            ForEach(shown) { row($0, isBest: $0 == best) }
        }
        HStack {
            if folds {
                Button { showsAll.toggle() } label: { Text(showsAll ? "Tampilkan lebih sedikit" : "Tampilkan semua \(files.count) ukuran").small() }
                    .buttonStyle(Ghost(filled: true, radius: 8))
            }
            Spacer()
            if let free { Text("Sisa disk \(Format.file(free))").font(.caption).foregroundStyle(Theme.muted) }
        }
    }

    private func row(_ file: HubFile, isBest: Bool) -> some View {
        let name = ModelName.hub(model.id, tag: file.tag)
        let pull = state.pulls.first { $0.name == name }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.tag).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if isBest { Badge("Disarankan", color: Theme.ink) }
                }
                if !file.quality.isEmpty { Text(file.quality).font(.caption).foregroundStyle(Theme.muted) }
            }
            Spacer()
            fit(file)
            Text(Format.file(file.sizeBytes)).monospacedDigit().foregroundStyle(Theme.muted).frame(width: 74, alignment: .trailing)
            Group {
                if state.isInstalled(name) {
                    Label("Terpasang", systemImage: "checkmark").small().foregroundStyle(Theme.muted)
                } else if let pull, pull.failure == nil {
                    Button { state.cancelDownload(name) } label: { Text(pull.stage != nil ? "Memeriksa… · Batal" : pull.completed > 0 ? "\(Int((pull.fraction ?? 0) * 100))% · Batal" : "Batal").monospacedDigit().small() }
                        .buttonStyle(Ghost(filled: true, radius: 8))
                } else if isBest {
                    Button { state.download(name, size: file.sizeBytes) } label: { Text("Unduh").small() }.buttonStyle(Solid())
                } else {
                    Button { state.download(name, size: file.sizeBytes) } label: { Text("Unduh").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                }
            }
            .accessibilityHint("\(file.tag), \(Format.file(file.sizeBytes))")
            .frame(width: 96, alignment: .trailing)
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder private func fit(_ file: HubFile) -> some View {
        if let free, file.sizeBytes > free {
            Badge("Disk tidak cukup", color: Theme.warning)
        } else {
            switch ModelFit.of(file.sizeBytes, memory: Mac.memory) {
            case .good: EmptyView()
            case .tight: Badge("RAM pas-pasan").help("Perkiraan. Tutup app lain saat memakainya.")
            case .tooBig: Badge("Terlalu besar untuk RAM", color: Theme.warning).help("Perkiraan untuk RAM \(Format.bytes(Mac.memory))")
            }
        }
    }

    /// Room left where our own server keeps models; another server's folder is not known.
    private var free: Int64? {
        guard let server = state.server, server.status == "running" else { return nil }
        var folder = URL(fileURLWithPath: server.settings.modelsDir)
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
    }
}
