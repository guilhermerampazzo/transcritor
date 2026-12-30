import Foundation
import CryptoKit
import SQLite3
import AppKit
import AVFoundation

let appSupportDir: URL = {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let dir = base.appendingPathComponent("Transcritor", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return dir
}()

let keyFileURL = appSupportDir.appendingPathComponent("openrouter.key")
let cacheDBURL = appSupportDir.appendingPathComponent("transcricoes.sqlite")

// MARK: - Label parsing

func cleanLabel(_ raw: String) -> String {
    let dropped: Set<Unicode.Scalar> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{FEFF}"]
    var out = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !dropped.contains($0) }))
    out = out.replacingOccurrences(of: "\n", with: " ")
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

enum BubbleKind: String {
    case voice
    case video

    var dbMessageType: Int32 { self == .voice ? 3 : 2 }
}

struct Bubble {
    let key: String
    let frame: CGRect          // AX coordinates (origin top-left of primary display)
    let desc: String
    let kind: BubbleKind
    let duration: Int
    let hour: Int
    let minute: Int
    let fromMe: Bool
    let chat: String
}

func parseMediaBubble(desc raw: String, frame: CGRect, chat: String, occurrence: Int) -> Bubble? {
    let d = cleanLabel(raw)
    let lower = d.lowercased() as NSString
    let full = NSRange(location: 0, length: lower.length)

    // Respostas citam a mensagem original depois de "Mensagem citada." / "Quoted message".
    // A mídia real vem antes desse marcador; o trecho citado não deve contar como mídia.
    let quoteRegex = try! NSRegularExpression(pattern: "(?i)(mensagem citada|quoted message|message quoted)")
    let quoteMatch = quoteRegex.firstMatch(in: lower as String, range: full)
    let actualLen = quoteMatch.map { $0.range.location } ?? lower.length
    let actual = lower.substring(with: NSRange(location: 0, length: actualLen)) as NSString

    // Áudio: "Mensagem de voz, Duração:", "Voice message from X, Duration:", "Sua mensagem de voz, Duração:", "Your voice message, Duration:"
    // Vídeo: "Vídeo, Duração:", "Video, Duration:", "Sua mensagem, Vídeo, Duração:" etc.
    let voiceRegex = try! NSRegularExpression(pattern: "(?i)(sua mensagem de voz|your voice message|mensagem de voz(?: de [^,]+)?|voice message(?: from [^,]+)?)\\s*,\\s*(?:dura[çc][ãa]o|duration)\\s*:")
    let videoRegex = try! NSRegularExpression(pattern: "(?i)(v[ií]deo|video)\\s*,\\s*(?:dura[çc][ãa]o|duration)\\s*:")
    let actualRange = NSRange(location: 0, length: actual.length)
    let kind: BubbleKind
    let matched: NSTextCheckingResult
    if let vm = voiceRegex.firstMatch(in: actual as String, range: actualRange) {
        kind = .voice; matched = vm
    } else if let vid = videoRegex.firstMatch(in: actual as String, range: actualRange) {
        kind = .video; matched = vid
    } else {
        return nil
    }

    let mediaStart = matched.range.location
    let segment = actual.substring(from: mediaStart) as NSString
    let segRange = NSRange(location: 0, length: segment.length)
    let prefix = actual.substring(to: mediaStart).lowercased()
    let marker = actual.substring(with: matched.range(at: 1)).lowercased()

    // Duração: "Duração: 1 minuto e 9 segundos", "Duration: 16 seconds"
    var seconds = 0
    let durRegex = try! NSRegularExpression(pattern: "(\\d+)\\s*(segundos?|minutos?|horas?|seconds?|minutes?|hours?)", options: [.caseInsensitive])
    for m in durRegex.matches(in: segment as String, range: segRange) {
        guard let n = Int(segment.substring(with: m.range(at: 1))) else { continue }
        let unit = segment.substring(with: m.range(at: 2)).lowercased()
        if unit.hasPrefix("segundo") || unit.hasPrefix("second") { seconds += n }
        else if unit.hasPrefix("minuto") || unit.hasPrefix("minute") { seconds += n * 60 }
        else if unit.hasPrefix("hora") || unit.hasPrefix("hour") { seconds += n * 3600 }
    }

    // Horário: último HH:MM / HH.MM da própria mídia (24h ou 12h com AM/PM)
    var hour = -1, minute = -1
    let timeRegex = try! NSRegularExpression(pattern: "(?<!\\d)(\\d{1,2})[:.](\\d{2})(?!\\d)(\\s*[ap]\\.?m\\.?)?", options: [.caseInsensitive])
    if let m = timeRegex.matches(in: segment as String, range: segRange).last {
        hour = Int(segment.substring(with: m.range(at: 1))) ?? -1
        minute = Int(segment.substring(with: m.range(at: 2))) ?? -1
        if m.range(at: 3).location != NSNotFound {
            let suffix = segment.substring(with: m.range(at: 3)).lowercased()
            if suffix.contains("p"), hour < 12 { hour += 12 }
            if suffix.contains("a"), hour == 12 { hour = 0 }
        }
    }
    guard seconds > 0, hour >= 0, minute >= 0, hour < 24, minute < 60 else { return nil }

    let fromMe = prefix.contains("sua mensagem") || prefix.contains("your message") || prefix.contains("enviada para") || prefix.contains("sent to")
        || marker.hasPrefix("sua mensagem") || marker.hasPrefix("your voice")
    return Bubble(key: "\(chat)|\(kind.rawValue)|\(d)#\(occurrence)", frame: frame, desc: d, kind: kind, duration: seconds, hour: hour, minute: minute, fromMe: fromMe, chat: chat)
}

// MARK: - WhatsApp database (read-only)

struct VoiceNote {
    let url: URL
    let date: Date
    let duration: Double
    let fromMe: Bool
}

enum ResolveError: LocalizedError {
    case noDiskAccess
    case ambiguous
    case notFound
    case notDownloaded

    var errorDescription: String? {
        switch self {
        case .noDiskAccess: return "Sem permissão para ler os áudios do WhatsApp."
        case .ambiguous: return "Encontrei mais de um arquivo compatível com esta mensagem, então não enviei nada para evitar transcrever o arquivo errado. Use o botão direito na mensagem → Salvar em Downloads e o app transcreve o arquivo salvo."
        case .notFound: return "Não encontrei o arquivo correspondente a esta mensagem no banco local do WhatsApp."
        case .notDownloaded: return "Este arquivo ainda não foi baixado neste Mac. Abra-o no WhatsApp para baixar e tente de novo."
        }
    }
}

enum WhatsAppDB {
    static let bundleID = "net.whatsapp.WhatsApp"
    static let container = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared", isDirectory: true)
    static let dbURL = container.appendingPathComponent("ChatStorage.sqlite")

    static func canRead() -> Bool {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK else { return false }
        return sqlite3_exec(db, "SELECT 1 FROM ZWAMESSAGE LIMIT 1", nil, nil, nil) == SQLITE_OK
    }

    private static func notes(chatName: String, messageType: Int32) -> [VoiceNote] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT i.ZMEDIALOCALPATH, m.ZMESSAGEDATE, i.ZMOVIEDURATION, m.ZISFROMME
            FROM ZWAMESSAGE m
            JOIN ZWAMEDIAITEM i ON i.Z_PK = m.ZMEDIAITEM
            JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
            WHERE m.ZMESSAGETYPE = ? AND s.ZPARTNERNAME = ?
            ORDER BY m.ZMESSAGEDATE DESC LIMIT 600
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int(stmt, 1, messageType)
        sqlite3_bind_text(stmt, 2, chatName, -1, transient)
        var out: [VoiceNote] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let p = sqlite3_column_text(stmt, 0) else { continue }
            let rel = String(cString: p)
            let url = container.appendingPathComponent("Message").appendingPathComponent(rel)
            out.append(VoiceNote(url: url,
                                 date: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 1)),
                                 duration: sqlite3_column_double(stmt, 2),
                                 fromMe: sqlite3_column_int(stmt, 3) == 1))
        }
        return out
    }

    /// Finds the unique audio file for a visible voice bubble. Never guesses when ambiguous.
    static func resolve(_ bubble: Bubble) -> Result<URL, ResolveError> {
        guard canRead() else { return .failure(.noDiskAccess) }
        let cal = Calendar.current
        let all = notes(chatName: bubble.chat, messageType: bubble.kind.dbMessageType)
        let candidates = all.filter { n in
            let c = cal.dateComponents([.hour, .minute], from: n.date)
            guard c.hour == bubble.hour, c.minute == bubble.minute else { return false }
            guard n.fromMe == bubble.fromMe else { return false }
            return abs(n.duration.rounded() - Double(bubble.duration)) <= 1.0
        }
        guard !candidates.isEmpty else { return .failure(.notFound) }
        guard candidates.count == 1 else { return .failure(.ambiguous) }
        let note = candidates[0]
        guard FileManager.default.fileExists(atPath: note.url.path) else { return .failure(.notDownloaded) }
        return .success(note.url)
    }
}


// MARK: - Paragraph formatting (local post-processing, same model)

/// Reorganiza o texto corrido do Whisper em parágrafos legíveis, sem chamar nenhum modelo.
/// Respeita quebras de linha já existentes, evita cortar em abreviações e agrupa frases
/// até ~260–450 caracteres por parágrafo.
func formatParagraphs(_ raw: String) -> String {
    let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let blocks = normalized.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    var out: [String] = []
    for block in blocks {
        let sentences = splitSentences(block)
        guard !sentences.isEmpty else { continue }
        var paragraph: [String] = []
        var length = 0
        func flush() {
            if !paragraph.isEmpty {
                out.append(paragraph.joined(separator: " "))
                paragraph.removeAll()
                length = 0
            }
        }
        for sentence in sentences {
            if !paragraph.isEmpty, (length >= 260 && paragraph.count >= 2) || paragraph.count >= 4 {
                flush()
            }
            paragraph.append(sentence)
            length += sentence.count + (paragraph.count > 1 ? 1 : 0)
        }
        flush()
    }
    return out.joined(separator: "\n\n")
}

private let sentenceBoundaryRegex = try! NSRegularExpression(pattern: "(?<=[.!?…])\\s+")

private func splitSentences(_ block: String) -> [String] {
    let ns = block as NSString
    var pieces: [String] = []
    var last = 0
    for m in sentenceBoundaryRegex.matches(in: block, range: NSRange(location: 0, length: ns.length)) {
        let piece = ns.substring(with: NSRange(location: last, length: m.range.location - last)).trimmingCharacters(in: .whitespaces)
        if !piece.isEmpty { pieces.append(piece) }
        last = m.range.location + m.range.length
    }
    let tail = ns.substring(from: last).trimmingCharacters(in: .whitespaces)
    if !tail.isEmpty { pieces.append(tail) }
    guard !pieces.isEmpty else { return [] }

    let abbreviations: Set<String> = ["sr","sra","srs","sras","dr","dra","prof","profa","eng","eng.ª","etc","ex","p.ex","av","aprox","min","max","nº","no","art","fig","ref","vs","obs","cel","tel"]
    var merged: [String] = []
    for piece in pieces {
        if let prev = merged.last, shouldMerge(prev: prev, next: piece, abbreviations: abbreviations) {
            merged[merged.count - 1] = prev + " " + piece
        } else {
            merged.append(piece)
        }
    }
    return merged
}

private func shouldMerge(prev: String, next: String, abbreviations: Set<String>) -> Bool {
    guard let first = next.first else { return true }
    if first.isLowercase || first.isNumber { return true }
    let trimmed = prev.trimmingCharacters(in: CharacterSet(charactersIn: ".!?… ")).lowercased()
    let lastWord = trimmed.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
    let bare = lastWord.replacingOccurrences(of: ".", with: "")
    if abbreviations.contains(bare) || abbreviations.contains(lastWord) { return true }
    if bare.count == 1, CharacterSet.letters.contains(bare.unicodeScalars.first!) { return true }
    return false
}

// MARK: - Video → audio extraction (AVFoundation, no ffmpeg)

enum AudioExtractError: LocalizedError {
    case noAudio
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noAudio: return "Este vídeo não tem faixa de áudio para transcrever."
        case .failed(let detail): return "Não consegui extrair o áudio do vídeo: \(detail)"
        }
    }
}

enum AudioExtractor {
    static let tempDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Transcritor/tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }()

    /// Extrai a faixa de áudio do vídeo para um M4A (AAC) temporário. O chamador apaga o arquivo depois.
    static func extractAudio(from videoURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let tracks = asset.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw AudioExtractError.noAudio }
        let out = tempDir.appendingPathComponent("audio-\(UUID().uuidString).m4a")
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw AudioExtractError.failed("exportador de áudio indisponível")
        }
        session.outputURL = out
        session.outputFileType = .m4a
        session.shouldOptimizeForNetworkUse = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.exportAsynchronously {
                switch session.status {
                case .completed:
                    continuation.resume()
                case .failed:
                    continuation.resume(throwing: AudioExtractError.failed(session.error?.localizedDescription ?? "falha ao exportar"))
                case .cancelled:
                    continuation.resume(throwing: AudioExtractError.failed("exportação cancelada"))
                default:
                    continuation.resume(throwing: AudioExtractError.failed("não foi possível extrair o áudio"))
                }
            }
        }
        guard FileManager.default.fileExists(atPath: out.path) else {
            throw AudioExtractError.failed("arquivo de áudio não foi gerado")
        }
        return out
    }
}

func clearTempAudioFiles() {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: AudioExtractor.tempDir, includingPropertiesForKeys: nil) else { return }
    for u in items { try? fm.removeItem(at: u) }
}

// MARK: - Hashing & audio format

func sha256Hex(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let data = try handle.read(upToCount: 1 << 16) ?? Data()
        if data.isEmpty { break }
        hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func audioFormat(of url: URL) -> String {
    let handle = try? FileHandle(forReadingFrom: url)
    defer { try? handle?.close() }
    let head = (try? handle?.read(upToCount: 16)) ?? Data()
    let bytes = [UInt8](head)
    func ascii(_ range: Range<Int>) -> String {
        guard bytes.count >= range.upperBound else { return "" }
        return String(bytes: bytes[range], encoding: .ascii) ?? ""
    }
    if ascii(0..<4) == "OggS" { return "ogg" }
    if ascii(0..<4) == "RIFF" { return "wav" }
    if ascii(0..<4) == "fLaC" { return "flac" }
    if ascii(4..<8) == "ftyp" { return "m4a" }
    if ascii(0..<3) == "ID3" { return "mp3" }
    if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 { return "mp3" }
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "oga", "opus", "ogg": return "ogg"
    case "m4a", "mp4", "aac": return "m4a"
    case "mp3": return "mp3"
    case "flac": return "flac"
    case "wav": return "wav"
    default: return "ogg"
    }
}

// MARK: - Transcript cache (SQLite, text only)

struct Transcript {
    let text: String
    let model: String
    let durationSeconds: Double
    let costUSD: Double
    let createdAt: Date
}

final class TranscriptStore {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "transcritor.store")

    init() {
        queue.sync { open() }
    }
    deinit { sqlite3_close(db) }

    private func open() {
        if sqlite3_open_v2(cacheDBURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            sqlite3_close(db); db = nil; return
        }
        sqlite3_exec(db, "PRAGMA journal_mode=DELETE; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-2048;", nil, nil, nil)
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS transcricoes (
              audio_sha256 TEXT PRIMARY KEY,
              texto TEXT NOT NULL,
              modelo TEXT NOT NULL,
              idioma TEXT NOT NULL DEFAULT 'pt',
              duracao_s REAL NOT NULL DEFAULT 0,
              custo_usd REAL NOT NULL DEFAULT 0,
              criado_em REAL NOT NULL
            );
            """, nil, nil, nil)
    }

    func get(_ hash: String) -> Transcript? {
        queue.sync {
            guard let db else { return nil }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT texto, modelo, duracao_s, custo_usd, criado_em FROM transcricoes WHERE audio_sha256 = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, hash, -1, transient)
            guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
            return Transcript(text: String(cString: c),
                              model: sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "",
                              durationSeconds: sqlite3_column_double(stmt, 2),
                              costUSD: sqlite3_column_double(stmt, 3),
                              createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)))
        }
    }

    func save(hash: String, transcript: Transcript) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO transcricoes (audio_sha256, texto, modelo, idioma, duracao_s, custo_usd, criado_em) VALUES (?,?,?,?,?,?,?)", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, hash, -1, transient)
            sqlite3_bind_text(stmt, 2, transcript.text, -1, transient)
            sqlite3_bind_text(stmt, 3, transcript.model, -1, transient)
            sqlite3_bind_text(stmt, 4, "pt", -1, transient)
            sqlite3_bind_double(stmt, 5, transcript.durationSeconds)
            sqlite3_bind_double(stmt, 6, transcript.costUSD)
            sqlite3_bind_double(stmt, 7, transcript.createdAt.timeIntervalSince1970)
            sqlite3_step(stmt)
        }
    }

    func stats() -> (count: Int, bytes: Int64) {
        queue.sync {
            guard let db else { return (0, 0) }
            var count = 0
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM transcricoes", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW { count = Int(sqlite3_column_int64(stmt, 0)) }
                sqlite3_finalize(stmt)
            }
            var pages: Int64 = 0, pageSize: Int64 = 0
            if sqlite3_prepare_v2(db, "PRAGMA page_count", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW { pages = sqlite3_column_int64(stmt, 0) }
                sqlite3_finalize(stmt)
            }
            if sqlite3_prepare_v2(db, "PRAGMA page_size", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW { pageSize = sqlite3_column_int64(stmt, 0) }
                sqlite3_finalize(stmt)
            }
            return (count, pages * pageSize)
        }
    }

    @discardableResult
    func clearAll() -> (count: Int, bytes: Int64) {
        let before = stats()
        queue.sync {
            guard let db else { return }
            sqlite3_exec(db, "DELETE FROM transcricoes; VACUUM;", nil, nil, nil)
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: cacheDBURL.path + suffix)
        }
        return before
    }
}

// MARK: - OpenRouter

enum OpenRouterError: LocalizedError {
    case missingKey
    case http(Int, String)
    case empty
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .missingKey: return "Chave da OpenRouter não encontrada. Configure o arquivo openrouter.key nas configurações do app."
        case .http(let code, let message):
            if code == 402 {
                return "A OpenRouter exige saldo mínimo de US$ 0,50 na conta para transcrever áudio. Adicione créditos em openrouter.ai/settings/credits e toque em Tentar novamente."
            }
            return "OpenRouter (\(code)): \(message)"
        case .empty: return "A OpenRouter respondeu sem texto."
        case .transport(let m): return "Falha de conexão: \(m)"
        }
    }
}

final class OpenRouterClient {
    static let model = "openai/whisper-large-v3-turbo"
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 90
        cfg.timeoutIntervalForResource = 150
        cfg.httpAdditionalHeaders = ["User-Agent": "Transcritor/1.0 (macOS)"]
        session = URLSession(configuration: cfg)
    }

    private func apiKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return env.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let s = try? String(contentsOf: keyFileURL, encoding: .utf8) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return nil
    }

    func transcribe(fileURL: URL) async throws -> Transcript {
        guard let key = apiKey() else { throw OpenRouterError.missingKey }
        let audio = try Data(contentsOf: fileURL)
        let format = audioFormat(of: fileURL)
        let payload: [String: Any] = [
            "model": Self.model,
            "language": "pt",
            "input_audio": ["data": audio.base64EncodedString(), "format": format]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw OpenRouterError.transport(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var message = String(data: data.prefix(300), encoding: .utf8) ?? "erro desconhecido"
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = obj["error"] as? [String: Any], let m = err["message"] as? String { message = m }
            throw OpenRouterError.http(status, message)
        }
        struct Resp: Decodable {
            struct Usage: Decodable { let cost: Double?; let seconds: Double? }
            let text: String?
            let usage: Usage?
        }
        let parsed = try JSONDecoder().decode(Resp.self, from: data)
        let text = (parsed.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OpenRouterError.empty }
        return Transcript(text: text, model: Self.model, durationSeconds: parsed.usage?.seconds ?? 0, costUSD: parsed.usage?.cost ?? 0, createdAt: Date())
    }
}
