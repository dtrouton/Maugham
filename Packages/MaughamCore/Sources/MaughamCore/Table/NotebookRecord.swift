import Foundation

/// **What Scribe knows about a notebook's pages that is not the writer's
/// words** (handwritten pages plan 2, D6): per page, whether it has been read,
/// the hash of the section text Scribe last wrote, what it doubted and what it
/// left out. Derived state: deleting the file costs the state, never a word.
///
/// At `.maugham/notebooks/<notebook id>.json`, one file per notebook, keyed
/// by the notebook group's item id and, inside, by each page's item id, so a
/// move or rename never stales it. `ResearchNoteRecord`'s shape: no device in
/// the name, written whole and atomically, removed with the item.
///
/// Tolerant (ADR 0015): a key it does not know is skipped, so a newer build's
/// fields cost nothing here, and a page or doubt that does not read is dropped
/// rather than failing the rest. (A write from this build drops the keys it
/// skipped.)
public struct NotebookRecord: Codable, Equatable, Sendable {

    /// Page item id → that page's state. A page with no entry is unread.
    public var pages: [String: Page]

    public init(pages: [String: Page] = [:]) {
        self.pages = pages
    }

    /// Page `pageId`'s state; a page with no entry is `Page()`, unread.
    public func page(_ pageId: String) -> Page { pages[pageId] ?? Page() }

    public enum State: String, Codable, Sendable {
        case unread, read, failed
    }

    /// A normalised rectangle on the page image: 0–1, top-left origin.
    public struct Region: Codable, Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        /// A region that lies on the page (`read_document`'s own bounds), or nil.
        public init?(validX x: Double, y: Double, width: Double, height: Double) {
            let unit = 0.0...1.0
            guard unit.contains(x), unit.contains(y), width > 0, height > 0,
                  x + width <= 1 + 1e-9, y + height <= 1 + 1e-9 else { return nil }
            self.init(x: x, y: y, width: width, height: height)
        }
    }

    /// Something Scribe was not sure of: the words as written in the text,
    /// why, and where on the page.
    public struct Doubt: Codable, Equatable, Sendable {
        public let quote: String
        public let reason: String
        public let region: Region?
        /// The writer settled it as it stands (plan 3, D5). A doubt whose
        /// quote is gone from the text is settled without it
        /// (`NotebookReview.standing(of:inText:)`).
        public var settled: Bool

        public init(quote: String, reason: String, region: Region?, settled: Bool = false) {
            self.quote = quote
            self.reason = reason
            self.region = region
            self.settled = settled
        }

        enum CodingKeys: String, CodingKey { case quote, reason, region, settled }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            quote = try c.decode(String.self, forKey: .quote)
            reason = try c.decode(String.self, forKey: .reason)
            region = (try? c.decodeIfPresent(Region.self, forKey: .region)) ?? nil
            settled = ((try? c.decodeIfPresent(Bool.self, forKey: .settled)) ?? nil) ?? false
        }
    }

    /// One passage of crossed-out writing, counted, and where it is.
    public struct LeftOut: Codable, Equatable, Sendable {
        public let region: Region?

        public init(region: Region?) { self.region = region }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            region = (try? c.decodeIfPresent(Region.self, forKey: .region)) ?? nil
        }
    }

    public struct Page: Codable, Equatable, Sendable {
        public var state: State
        /// The hash of the section text Scribe last wrote for this page
        /// (`TranscriptionSections.contentHash(ofText:)`).
        public var scribeHash: String?
        public var doubts: [Doubt]
        public var leftOut: [LeftOut]
        public var continuesFromPrevious: Bool?
        /// Why the last read failed, in the writer's words.
        public var failure: String?
        /// Why the last check failed (D10): the page stays read.
        public var checkFailure: String?
        public var readAt: Date?
        /// The hash of the section's text when the writer confirmed it
        /// against the photograph (plan 3, D3); nil until they do. The page
        /// is checked while its section still hashes to it
        /// (`NotebookReview.state(confirmedHash:section:)`). An older build
        /// rewriting the record drops it: that costs the checkmark, never a word.
        public var confirmedHash: String?
        public var confirmedAt: Date?

        public init(state: State = .unread, scribeHash: String? = nil, doubts: [Doubt] = [],
                    leftOut: [LeftOut] = [], continuesFromPrevious: Bool? = nil,
                    failure: String? = nil, checkFailure: String? = nil, readAt: Date? = nil,
                    confirmedHash: String? = nil, confirmedAt: Date? = nil) {
            self.state = state
            self.scribeHash = scribeHash
            self.doubts = doubts
            self.leftOut = leftOut
            self.continuesFromPrevious = continuesFromPrevious
            self.failure = failure
            self.checkFailure = checkFailure
            self.readAt = readAt
            self.confirmedHash = confirmedHash
            self.confirmedAt = confirmedAt
        }

        enum CodingKeys: String, CodingKey {
            case state
            case scribeHash = "scribe_hash"
            case doubts
            case leftOut = "left_out"
            case continuesFromPrevious = "continues_from_previous"
            case failure
            case checkFailure = "check_failure"
            case readAt = "read_at"
            case confirmedHash = "confirmed_hash"
            case confirmedAt = "confirmed_at"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .unread
            scribeHash = (try? c.decodeIfPresent(String.self, forKey: .scribeHash)) ?? nil
            doubts = ((try? c.decodeIfPresent([Tolerant<Doubt>].self, forKey: .doubts)) ?? nil)?
                .compactMap(\.value) ?? []
            leftOut = ((try? c.decodeIfPresent([Tolerant<LeftOut>].self, forKey: .leftOut)) ?? nil)?
                .compactMap(\.value) ?? []
            continuesFromPrevious = (try? c.decodeIfPresent(Bool.self, forKey: .continuesFromPrevious)) ?? nil
            failure = (try? c.decodeIfPresent(String.self, forKey: .failure)) ?? nil
            checkFailure = (try? c.decodeIfPresent(String.self, forKey: .checkFailure)) ?? nil
            readAt = (try? c.decodeIfPresent(Date.self, forKey: .readAt)) ?? nil
            confirmedHash = (try? c.decodeIfPresent(String.self, forKey: .confirmedHash)) ?? nil
            confirmedAt = (try? c.decodeIfPresent(Date.self, forKey: .confirmedAt)) ?? nil
        }
    }

    enum CodingKeys: String, CodingKey { case pages }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([String: Tolerant<Page>].self, forKey: .pages)) ?? nil
        pages = (raw ?? [:]).compactMapValues(\.value)
    }

    /// One element that may not read: nil instead of failing its container.
    struct Tolerant<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    // MARK: - On disk

    /// The folder every notebook record lives in, project-relative. Spelled here only.
    public static let folder = ".maugham/notebooks"

    /// **Where notebook `notebookId`'s record lives**: `<folder>/<id>.json`,
    /// through `SafeRelativePath` (tripwire 58), as `ResearchNoteRecord`'s.
    public static func fileURL(forNotebook notebookId: String, in projectURL: URL) throws -> URL {
        try SafeRelativePath.requireDocId(notebookId)
        return try SafeRelativePath.resolveFile(named: "\(notebookId).json", in: folder, under: projectURL)
    }

    /// Notebook `notebookId`'s record, or nil when it has none. Throws for an
    /// id that cannot name a file, or a file that is there but does not read.
    public static func read(forNotebook notebookId: String, in projectURL: URL) throws -> NotebookRecord? {
        let url = try fileURL(forNotebook: notebookId, in: projectURL)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url) // adr-0018-ok: a notebook's derived record JSON, not manuscript
        return try decoder.decode(NotebookRecord.self, from: data)
    }

    /// **What a caller shows**: the record, or nothing read yet when it is
    /// missing or does not read. Never an error: the record is derived state.
    public static func load(forNotebook notebookId: String, in projectURL: URL) -> NotebookRecord {
        ((try? read(forNotebook: notebookId, in: projectURL)) ?? nil) ?? NotebookRecord()
    }

    /// Writes notebook `notebookId`'s record, replacing any there, atomically.
    public static func write(_ record: NotebookRecord, forNotebook notebookId: String,
                             in projectURL: URL) throws {
        let url = try fileURL(forNotebook: notebookId, in: projectURL)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: url, options: .atomic)
    }

    /// Removes the records of notebooks destroyed for good (never one in the
    /// Trash: a restore needs it). Ids that cannot name a file are skipped.
    public static func remove(forItems ids: Set<String>, in projectURL: URL) {
        ResearchItemFiles.remove(forItems: ids, in: projectURL, fileURL: fileURL(forNotebook:in:))
    }

    /// Removes the record of every notebook not in `liveItemIds` older than
    /// `minimumAge`, as `ResearchNoteRecord.sweepOrphans` does.
    public static func sweepOrphans(liveItemIds: Set<String>, in projectURL: URL,
                                    minimumAge: TimeInterval, now: Date = Date()) {
        ResearchItemFiles.sweepOrphans(
            liveItemIds: liveItemIds, in: projectURL, folder: folder, minimumAge: minimumAge,
            now: now, fileURL: fileURL(forNotebook:in:))
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
