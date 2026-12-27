import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@main
struct UTAURecorderApp: App {
    @StateObject private var store = RecorderStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .task { await store.bootstrap() }
        }
    }
}

struct ReclistItem: Identifiable, Hashable {
    var id = UUID()
    var index: Int
    var romaji: String
    var kana: String
    var fileName: String
    var oto: OtoSettings
}

struct OtoSettings: Hashable {
    var alias: String = ""
    var offset: Double = 0
    var consonant: Double = 100
    var cutoff: Double = 200
    var preutterance: Double = 50
    var overlap: Double = 30
}

struct CharacterInfo: Hashable {
    var name = "Minimum CV"
    var author = ""
    var image = ""
    var sample = ""
    var pitch = ""
}

final class RecorderStore: ObservableObject {
    @Published var recListName = "Minimum CV"
    @Published var character = CharacterInfo()
    @Published var items: [ReclistItem] = []
    @Published var currentIndex = 0
    @Published var isRecording = false
    @Published var isPlaying = false
    @Published var micGranted = false
    @Published var status = "Ready"

    private let engine = AudioEngine()
    private var lastImportURL: URL?

    var currentItem: ReclistItem? {
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    var currentFileExists: Bool {
        guard let item = currentItem else { return false }
        return FileManager.default.fileExists(atPath: fileURL(for: item).path)
    }

    var recordedCount: Int {
        items.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }.count
    }

    var displayFolder: String {
        "Documents/UTAU_recordings/\(character.name)"
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var rootFolder: URL {
        documents.appendingPathComponent("UTAU_recordings", isDirectory: true)
    }

    var characterFolder: URL {
        rootFolder.appendingPathComponent(Self.sanitize(character.name), isDirectory: true)
    }

    func bootstrap() async {
        ensureFolders()
        if items.isEmpty {
            items = DefaultReclist.makeItems()
            recListName = "Minimum CV (\(items.count))"
        }
        await requestMic()
        writeCharacterTxt()
        writeOtoIni()
    }

    @MainActor
    private func requestMic() async {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            status = "Audio session: \(error.localizedDescription)"
        }
        if #available(iOS 17.0, *) {
            micGranted = await AVAudioApplication.requestRecordPermission()
        } else {
            micGranted = await withCheckedContinuation { cont in
                session.requestRecordPermission { granted in cont.resume(returning: granted) }
            }
        }
        if !micGranted { status = "Microphone access denied" }
    }

    func ensureFolders() {
        try? FileManager.default.createDirectory(at: characterFolder, withIntermediateDirectories: true)
    }

    func select(_ item: ReclistItem) {
        stopPlayback()
        if let i = items.firstIndex(where: { $0.id == item.id }) { currentIndex = i }
    }

    func prev() {
        stopPlayback()
        if currentIndex > 0 { currentIndex -= 1 }
    }

    func next() {
        stopPlayback()
        if currentIndex < items.count - 1 { currentIndex += 1 }
    }

    func record() {
        stopPlayback()
        guard micGranted else { status = "Allow microphone access"; return }
        guard let item = currentItem else { return }
        ensureFolders()
        let url = fileURL(for: item)
        do {
            try engine.startRecording(url: url)
            isRecording = true
            status = "Recording: \(item.romaji)"
        } catch {
            status = "Recording error: \(error.localizedDescription)"
        }
    }

    func stop() {
        if isRecording {
            engine.stopRecording()
            isRecording = false
            writeOtoIni()
            writeCharacterTxt()
            status = "Saved \(recordedCount)/\(items.count)"
        }
        if isPlaying {
            stopPlayback()
        }
    }

    func togglePlayback() {
        if isPlaying {
            stopPlayback()
            return
        }
        guard !isRecording, let item = currentItem else { return }
        let url = fileURL(for: item)
        guard FileManager.default.fileExists(atPath: url.path) else {
            status = "No recording for \(item.romaji)"
            return
        }
        do {
            try engine.startPlaying(url: url) { [weak self] in
                DispatchQueue.main.async {
                    self?.isPlaying = false
                    self?.status = "Ready"
                }
            }
            isPlaying = true
            status = "Playing: \(item.romaji)"
        } catch {
            status = "Playback error: \(error.localizedDescription)"
        }
    }

    func stopPlayback() {
        engine.stopPlaying()
        if isPlaying {
            isPlaying = false
            status = "Ready"
        }
    }

    func importReclist(from url: URL) {
        stopPlayback()
        lastImportURL = url
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let parsed = Self.parseReclist(text)
            guard !parsed.isEmpty else { status = "Empty reclist"; return }
            items = parsed
            recListName = url.deletingPathExtension().lastPathComponent
            currentIndex = 0
            writeOtoIni()
            status = "Imported \(parsed.count) lines"
        } catch {
            status = "Could not read reclist"
        }
    }

    static func parseReclist(_ text: String) -> [ReclistItem] {
        var result: [ReclistItem] = []
        var idx = 1
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "," }).map(String.init)
            guard let romaji = parts.first else { continue }
            let kana = parts.count > 1 ? parts[1].replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "") : romaji
            result.append(ReclistItem(index: idx, romaji: romaji, kana: kana, fileName: "\(Self.sanitize(romaji)).wav", oto: OtoSettings(alias: romaji)))
            idx += 1
        }
        return result
    }

    func fileURL(for item: ReclistItem) -> URL {
        characterFolder.appendingPathComponent(item.fileName)
    }

    func updateCurrentOto(_ oto: OtoSettings) {
        guard items.indices.contains(currentIndex) else { return }
        items[currentIndex].oto = oto
        writeOtoIni()
    }

    func updateCharacter(_ info: CharacterInfo) {
        character = info
        ensureFolders()
        writeCharacterTxt()
        writeOtoIni()
    }

    func writeCharacterTxt() {
        ensureFolders()
        let lines = [
            "name=\(character.name)",
            "author=\(character.author)",
            character.image.isEmpty ? nil : "image=\(character.image)",
            character.sample.isEmpty ? nil : "sample=\(character.sample)",
            character.pitch.isEmpty ? nil : "pitch=\(character.pitch)"
        ].compactMap { $0 }
        try? lines.joined(separator: "\n").write(to: characterFolder.appendingPathComponent("character.txt"), atomically: true, encoding: .utf8)
    }

    func writeOtoIni() {
        ensureFolders()
        let body = items.sorted { $0.index < $1.index }.map { item in
            let o = item.oto
            let alias = o.alias.isEmpty ? item.romaji : o.alias
            return "\(item.fileName)=\(alias),\(num(o.offset)),\(num(o.consonant)),\(num(o.cutoff)),\(num(o.preutterance)),\(num(o.overlap))"
        }.joined(separator: "\r\n") + "\r\n"
        try? body.write(to: characterFolder.appendingPathComponent("oto.ini"), atomically: true, encoding: .utf8)
    }

    private func num(_ value: Double) -> String {
        var s = String(format: "%.3f", value)
        while s.contains(".") && s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func sanitize(_ s: String) -> String {
        let bad = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ()あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽぁぃぅぇぉゃゅょっ")).inverted
        let cleaned = s.components(separatedBy: bad).joined()
        return cleaned.isEmpty ? "character" : cleaned
    }
}

final class AudioEngine: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var onPlaybackFinished: (() -> Void)?

    func startRecording(url: URL) throws {
        stopPlaying()
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false
        ]
        recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder?.prepareToRecord()
        guard recorder?.record() == true else {
            throw NSError(domain: "UTAURecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "recorder?.record failed"])
        }
    }

    func stopRecording() {
        recorder?.stop()
        recorder = nil
    }

    func startPlaying(url: URL, onFinished: @escaping () -> Void) throws {
        stopPlaying()
        onPlaybackFinished = onFinished
        player = try AVAudioPlayer(contentsOf: url)
        player?.delegate = self
        player?.prepareToPlay()
        guard player?.play() == true else {
            throw NSError(domain: "UTAURecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "player?.play failed"])
        }
    }

    func stopPlaying() {
        player?.stop()
        player = nil
        onPlaybackFinished = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        self.player = nil
        onPlaybackFinished?()
        onPlaybackFinished = nil
    }
}

struct ContentView: View {
    @EnvironmentObject var store: RecorderStore
    @State private var showImporter = false
    @State private var showCharacter = false
    @State private var showOto = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 12) {
                    Text("UTAU Recorder")
                        .font(.title2).bold()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(white: 0.08))

                    HStack {
                        Text("Reclist:").foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal)

                    Text(store.recListName)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(white: 0.12))

                    Text("Save folder: \(store.displayFolder)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)

                    Spacer(minLength: 10)

                    if let item = store.currentItem {
                        Text(item.romaji)
                            .font(.system(size: 72, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.cyan)
                        Text("(\(item.kana))")
                            .font(.largeTitle)
                        Text("\(item.index) / \(store.items.count)")
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        darkButton("PREV") { store.prev() }.disabled(store.isRecording)
                        Button { store.record() } label: {
                            Text("REC").frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(.borderedProminent).tint(.red)
                        .disabled(store.isRecording)

                        darkButton("STOP") { store.stop() }.disabled(!store.isRecording && !store.isPlaying)

                        Button { store.togglePlayback() } label: {
                            Text(store.isPlaying ? "PAUSE" : "PLAY").frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(.bordered).tint(.cyan)
                        .disabled(store.isRecording || !store.currentFileExists)

                        darkButton("NEXT") { store.next() }.disabled(store.isRecording)
                    }
                    .padding(.horizontal)

                    Text("Recorded: \(store.recordedCount) / \(store.items.count)")
                        .foregroundStyle(.secondary)
                    Text(store.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Button("IMPORT RECLIST") { showImporter = true }
                            .buttonStyle(.bordered).tint(.cyan)
                        Button("CHARACTER") { showCharacter = true }
                            .buttonStyle(.bordered).tint(.cyan)
                    }
                    .padding(.horizontal)

                    List(store.items) { item in
                        Button {
                            store.select(item)
                            showOto = true
                        } label: {
                            HStack {
                                Text("\(item.index)").frame(width: 38, alignment: .leading).foregroundStyle(.secondary)
                                Text(item.romaji)
                                Spacer()
                                Text("(\(item.kana))").foregroundStyle(.secondary)
                                Image(systemName: "checkmark.circle.fill")
                                    .opacity(FileManager.default.fileExists(atPath: store.fileURL(for: item).path) ? 1 : 0)
                            }
                            .foregroundStyle(item.id == store.currentItem?.id ? Color.cyan : Color.primary)
                        }
                        .listRowBackground(item.id == store.currentItem?.id ? Color(white: 0.16) : Color.black)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
                .foregroundStyle(.white)
            }
            .navigationBarHidden(true)
            .fileImporter(isPresented: $showImporter, types: [.plainText, .text]) { result in
                if case .success(let url) = result { store.importReclist(from: url) }
            }
            .sheet(isPresented: $showCharacter) {
                CharacterSheet(store: store)
            }
            .sheet(isPresented: $showOto) {
                if let item = store.currentItem {
                    OtoSheet(item: item, store: store)
                }
            }
        }
    }

    private func darkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.bordered)
        .tint(Color(white: 0.18))
    }
}

struct CharacterSheet: View {
    @ObservedObject var store: RecorderStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var author: String
    @State private var image: String
    @State private var sample: String
    @State private var pitch: String

    init(store: RecorderStore) {
        self.store = store
        _name = State(initialValue: store.character.name)
        _author = State(initialValue: store.character.author)
        _image = State(initialValue: store.character.image)
        _sample = State(initialValue: store.character.sample)
        _pitch = State(initialValue: store.character.pitch)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("name", text: $name)
                TextField("author", text: $author)
                TextField("image", text: $image)
                TextField("sample", text: $sample)
                TextField("pitch", text: $pitch)
                Text("Folder: \(store.displayFolder)").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("character.txt")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.updateCharacter(CharacterInfo(name: name, author: author, image: image, sample: sample, pitch: pitch))
                        dismiss()
                    }
                }
            }
        }
    }
}

struct OtoSheet: View {
    let item: ReclistItem
    @ObservedObject var store: RecorderStore
    @Environment(\.dismiss) private var dismiss
    @State private var alias: String
    @State private var offset: String
    @State private var consonant: String
    @State private var cutoff: String
    @State private var preutterance: String
    @State private var overlap: String

    init(item: ReclistItem, store: RecorderStore) {
        self.item = item
        self.store = store
        _alias = State(initialValue: item.oto.alias)
        _offset = State(initialValue: String(item.oto.offset))
        _consonant = State(initialValue: String(item.oto.consonant))
        _cutoff = State(initialValue: String(item.oto.cutoff))
        _preutterance = State(initialValue: String(item.oto.preutterance))
        _overlap = State(initialValue: String(item.oto.overlap))
    }

    var body: some View {
        NavigationStack {
            Form {
                Text("\(item.index). \(item.romaji) (\(item.kana)) → \(item.fileName)")
                TextField("alias", text: $alias)
                TextField("offset / left blank", text: $offset).keyboardType(.numbersAndPunctuation)
                TextField("consonant / fixed", text: $consonant).keyboardType(.numbersAndPunctuation)
                TextField("cutoff / right blank", text: $cutoff).keyboardType(.numbersAndPunctuation)
                TextField("preutterance", text: $preutterance).keyboardType(.numbersAndPunctuation)
                TextField("overlap", text: $overlap).keyboardType(.numbersAndPunctuation)
            }
            .navigationTitle("oto.ini")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let oto = OtoSettings(
                            alias: alias,
                            offset: Double(offset) ?? 0,
                            consonant: Double(consonant) ?? 100,
                            cutoff: Double(cutoff) ?? 200,
                            preutterance: Double(preutterance) ?? 50,
                            overlap: Double(overlap) ?? 30
                        )
                        store.updateCurrentOto(oto)
                        dismiss()
                    }
                }
            }
        }
    }
}

enum DefaultReclist {
    static func makeItems() -> [ReclistItem] {
        let rows: [(String, String)] = [
            ("a","あ"),("i","い"),("u","う"),("e","え"),("o","お"),
            ("ka","か"),("ki","き"),("ku","く"),("ke","け"),("ko","こ"),
            ("sa","さ"),("shi","し"),("su","す"),("se","せ"),("so","そ"),
            ("ta","た"),("chi","ち"),("tsu","つ"),("te","て"),("to","と"),
            ("na","な"),("ni","に"),("nu","ぬ"),("ne","ね"),("no","の"),
            ("ha","は"),("hi","ひ"),("fu","ふ"),("he","へ"),("ho","ほ"),
            ("ma","ま"),("mi","み"),("mu","む"),("me","め"),("mo","も"),
            ("ya","や"),("yu","ゆ"),("yo","よ"),
            ("ra","ら"),("ri","り"),("ru","る"),("re","れ"),("ro","ろ"),
            ("wa","わ"),("wo","を"),("n","ん"),
            ("ga","が"),("gi","ぎ"),("gu","ぐ"),("ge","げ"),("go","ご"),
            ("za","ざ"),("ji","じ"),("zu","ず"),("ze","ぜ"),("zo","ぞ"),
            ("da","だ"),("de","で"),("do","ど"),
            ("ba","ば"),("bi","び"),("bu","ぶ"),("be","べ"),("bo","ぼ"),
            ("pa","ぱ"),("pi","ぴ"),("pu","ぷ"),("pe","ぺ"),("po","ぽ"),
            ("kya","きゃ"),("kyu","きゅ"),("kyo","きょ"),
            ("sha","しゃ"),("shu","しゅ"),("sho","しょ"),
            ("cha","ちゃ"),("chu","ちゅ"),("cho","ちょ"),
            ("nya","にゃ"),("nyu","にゅ"),("nyo","にょ"),
            ("hya","ひゃ"),("hyu","ひゅ"),("hyo","ひょ"),
            ("mya","みゃ"),("myu","みゅ"),("myo","みょ"),
            ("rya","りゃ"),("ryu","りゅ"),("ryo","りょ"),
            ("gya","ぎゃ"),("gyu","ぎゅ"),("gyo","ぎょ"),
            ("ja","じゃ"),("ju","じゅ"),("jo","じょ"),
            ("bya","びゃ"),("byu","びゅ"),("byo","びょ"),
            ("pya","ぴゃ"),("pyu","ぴゅ"),("pyo","ぴょ")
        ]
        return rows.enumerated().map { i, row in
            ReclistItem(index: i + 1, romaji: row.0, kana: row.1, fileName: "\(row.0).wav", oto: OtoSettings(alias: row.0))
        }
    }
}