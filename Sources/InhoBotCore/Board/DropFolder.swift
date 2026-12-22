import CryptoKit
import Foundation

/// The drop folder: files, videos and pictures agents leave for them to read, watch or preview. Agents write into `~/Drop` on the Mac; the board lists it (`GET
/// /api/drop`) and serves one file at a time (`GET /drop/file?path=…`) to their sign-in only. Read-only: the phone can't
/// delete or change anything there.
public struct DropFile: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case markdown, text, image, video, audio, pdf, other

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    /// Relative to the drop folder, `/`-separated, e.g. `reports/weekly.md`.
    public let path: String
    public let name: String
    /// The subfolder, "" at the top.
    public let folder: String
    public let size: Int64
    /// Seconds since 1970, as the Mac's file date.
    public let modified: Double
    public let kind: Kind

    public var id: String { path }
    public var modifiedDate: Date { Date(timeIntervalSince1970: modified) }

    public init(path: String, name: String, folder: String, size: Int64, modified: Double, kind: Kind) {
        self.path = path
        self.name = name
        self.folder = folder
        self.size = size
        self.modified = modified
        self.kind = kind
    }

    /// Markdown, text and video open in the app; the rest goes to Quick Look (zoom, PDF pages, audio, Office files).
    public var opensInApp: Bool { kind == .markdown || kind == .text || kind == .video }

    /// A folder name for the downloaded copy: changes when the file changes on the Mac, so an edit downloads again.
    public var cacheKey: String {
        let digest = SHA256.hash(data: Data("\(path)|\(modified)|\(size)".utf8))
        return digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// The name to save the copy under: the file's own name, made safe for a file name.
    public var safeName: String {
        let cleaned = name.map { $0 == "/" || $0 == ":" || $0.isNewline ? "_" : $0 }
        let result = String(cleaned).trimmingCharacters(in: .whitespaces)
        return result.isEmpty || result.hasPrefix(".") ? "file" + result : result
    }
}

public struct DropListing: Codable, Sendable, Equatable {
    /// Where the folder is on the Mac, e.g. `/Users/you/Drop`.
    public let folder: String
    /// Newest first.
    public let files: [DropFile]
    /// The board left older files out of the list (it sends the newest 500).
    public let truncated: Bool

    public init(folder: String, files: [DropFile], truncated: Bool = false) {
        self.folder = folder
        self.files = files
        self.truncated = truncated
    }

    /// `~/Drop` rather than `/Users/name/Drop`.
    public var displayFolder: String {
        let parts = folder.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Users" {
            return "~/" + parts.dropFirst(2).joined(separator: "/")
        }
        return folder
    }

    public func matching(_ search: String) -> [DropFile] {
        let words = search.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return files }
        return files.filter { file in
            let haystack = file.path.lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}

/// The Drop folder's brand folders. A file in a brand folder belongs to it; a loose file is placed by its name (JL-…,
/// NBTX-…, Touches-…); anything else is Others.
public enum DropBrand: String, CaseIterable, Sendable {
    /// What the owner sent from their phone (`~/Drop/From-Jamie`).
    case fromYou = "From you"
    case touches = "Touches"
    case pitchPlanner = "Pitch Planner"
    case nbtx = "NBTX"
    case whiteBoston = "WhiteBoston"
    case jl = "JL"
    case riversideFC = "Riverside FC"
    case others = "Others"

    /// Folder names and name starts that mean this brand (compared without case, spaces, dashes or underscores).
    var folderNames: [String] {
        switch self {
        case .fromYou: ["fromjamie"]
        case .touches: ["touches"]
        case .pitchPlanner: ["pitchplanner", "pp"]
        case .nbtx: ["nbtx", "nbtxguide"]
        case .whiteBoston: ["whiteboston", "wb"]
        case .jl: ["jl", "jamielane", "jlane"]
        case .riversideFC: ["riversidefc", "fc", "sampleworld"]
        case .others: ["others", "other"]
        }
    }

    static func squash(_ text: Substring) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    public static func of(_ file: DropFile) -> DropBrand {
        let parts = file.path.split(separator: "/")
        if parts.count > 1, let top = parts.first {
            let folder = squash(top)
            if let brand = allCases.first(where: { $0.folderNames.contains(folder) }) { return brand }
        }
        // A loose file (or one in another folder): its first word, e.g. "JL-Agents.mp4", "NBTX-Review-01.png".
        let words = file.path.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard let first = words.first.map(String.init) else { return .others }
        let joined = words.prefix(3).joined()
        for brand in allCases where brand != .others {
            if brand.folderNames.contains(first) || brand.folderNames.contains(where: { $0.count > 3 && joined.hasPrefix($0) }) {
                return brand
            }
        }
        let path = squash(Substring(file.path))
        for brand in allCases where brand != .others {
            if brand.folderNames.contains(where: { $0.count > 3 && path.contains($0) }) { return brand }
        }
        return .others
    }
}

/// What kind of file, for the Drop folder's type filter.
public enum DropType: String, CaseIterable, Sendable {
    case all = "All"
    case images = "Images"
    case videos = "Videos"
    case docs = "Docs"
    case audio = "Audio"
    case other = "Other"

    static let docSuffixes: Set<String> = ["doc", "docx", "pages", "rtf", "odt", "xls", "xlsx", "numbers", "csv",
                                           "ppt", "pptx", "key"]

    public static func of(_ file: DropFile) -> DropType {
        switch file.kind {
        case .image: return .images
        case .video: return .videos
        case .audio: return .audio
        case .markdown, .text, .pdf: return .docs
        case .other:
            let suffix = (file.name as NSString).pathExtension.lowercased()
            return docSuffixes.contains(suffix) ? .docs : .other
        }
    }
}

public enum DropSort: String, CaseIterable, Sendable {
    case newest = "Newest"
    case oldest = "Oldest"
    case name = "Name"
}

extension DropListing {
    /// The files to show: in one brand (nil = all), of one type, matching the search, in the chosen order.
    public func shown(brand: DropBrand?, type: DropType, search: String, sort: DropSort) -> [DropFile] {
        let files = matching(search).filter { file in
            (brand == nil || DropBrand.of(file) == brand) && (type == .all || DropType.of(file) == type)
        }
        switch sort {
        case .newest: return files.sorted { ($0.modified, $1.path) > ($1.modified, $0.path) }
        case .oldest: return files.sorted { ($0.modified, $0.path) < ($1.modified, $1.path) }
        case .name: return files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// How many files each brand holds (only brands with files), in the brands' order.
    public func brandCounts() -> [(brand: DropBrand, count: Int)] {
        var counts: [DropBrand: Int] = [:]
        for file in files { counts[DropBrand.of(file), default: 0] += 1 }
        return DropBrand.allCases.compactMap { brand in counts[brand].map { (brand, $0) } }
    }

    /// How many files of each type are in a brand (nil = all brands), only types with files.
    public func typeCounts(brand: DropBrand?) -> [(type: DropType, count: Int)] {
        var counts: [DropType: Int] = [:]
        for file in files where brand == nil || DropBrand.of(file) == brand { counts[DropType.of(file), default: 0] += 1 }
        return DropType.allCases.filter { $0 != .all }.compactMap { type in counts[type].map { (type, $0) } }
    }
}

/// Markdown split into blocks the phone can lay out (headings, lists, quotes, code, tables). Inline styling (bold,
/// links, code) is left to `AttributedString(markdown:)` per block.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(marker: String, indent: Int, text: String)
    case quote(String)
    case code(String)
    case table([[String]])
    case rule

    /// `keepLineBreaks` (chat bubbles): a line break inside a paragraph or quote stays a line break,
    /// as people write in chat, instead of joining the lines like a Markdown document.
    public static func parse(_ markdown: String, keepLineBreaks: Bool = false) -> [MarkdownBlock] {
        let join = keepLineBreaks ? "\n" : " "
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var table: [[String]] = []
        var code: [String]? = nil
        var fence = ""

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: join))); paragraph = [] }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: join))); quote = [] }
            if !table.isEmpty { blocks.append(.table(table)); table = [] }
        }

        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for raw in lines {
            let line = raw.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var open = code {
                if trimmed.hasPrefix(fence) && trimmed.allSatisfy({ String($0) == String(fence.first!) }) {
                    blocks.append(.code(open.joined(separator: "\n")))
                    code = nil
                } else {
                    open.append(raw)
                    code = open
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                fence = String(trimmed.prefix(3))
                code = []
                continue
            }
            if trimmed.isEmpty {
                flush()
                continue
            }
            if let heading = Self.heading(trimmed) {
                flush()
                blocks.append(heading)
                continue
            }
            if Self.isRule(trimmed) {
                flush()
                blocks.append(.rule)
                continue
            }
            if trimmed.hasPrefix("|") {
                if !paragraph.isEmpty || !quote.isEmpty {
                    let pending = table
                    table = []
                    flush()
                    table = pending
                }
                let cells = Self.cells(trimmed)
                if !cells.allSatisfy(Self.isSeparatorCell) { table.append(cells) }
                continue
            }
            if !table.isEmpty { flush() }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            if let item = Self.listItem(line) {
                flush()
                blocks.append(item)
                continue
            }
            // A line indented under a list item carries on that item.
            if paragraph.isEmpty, quote.isEmpty, line.hasPrefix("  "),
               case .listItem(let marker, let indent, let text)? = blocks.last {
                blocks[blocks.count - 1] = .listItem(marker: marker, indent: indent, text: text + join + trimmed)
                continue
            }
            if !quote.isEmpty { flush() }
            paragraph.append(trimmed)
        }
        if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    static func listItem(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix(while: { $0 == " " }).count
        let rest = line.dropFirst(indent)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            var text = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            var marker = "•"
            if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) }
            else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4) }
            return .listItem(marker: marker, indent: indent / 2, text: text)
        }
        let digits = rest.prefix(while: { $0.isNumber })
        if !digits.isEmpty, digits.count <= 3 {
            let after = rest.dropFirst(digits.count)
            if let dot = after.first, dot == "." || dot == ")", after.dropFirst().first == " " {
                return .listItem(marker: digits + ".", indent: indent / 2,
                                 text: String(after.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    static func cells(_ line: String) -> [String] {
        var body = Substring(line)
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func isSeparatorCell(_ cell: String) -> Bool {
        !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" } && cell.contains("-")
    }
}

/// A chat message in pieces the bubble lays out: runs of text blocks (one selectable text each), tables (a grid) and
/// rules (a line).
public enum BubbleSegment: Equatable, Sendable {
    case text([MarkdownBlock])
    case table([[String]])
    case rule

    public static func of(_ markdown: String) -> [BubbleSegment] {
        var segments: [BubbleSegment] = []
        var run: [MarkdownBlock] = []
        func flush() {
            if !run.isEmpty { segments.append(.text(run)); run = [] }
        }
        for block in MarkdownBlock.parse(markdown, keepLineBreaks: true) {
            switch block {
            case .table(let rows):
                flush()
                segments.append(.table(rows))
            case .rule:
                flush()
                if !segments.isEmpty { segments.append(.rule) }
            default:
                run.append(block)
            }
        }
        flush()
        if segments.last == .rule { segments.removeLast() }
        return segments
    }
}
