import TelegramSchema

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Caches the custom-emoji documents it fetches and their attributes.
///
/// ``attribute(documentID:now:)``, ``sets(documentIDs:now:)`` and
/// ``cachedSets(documentIDs:now:)`` read attributes. Their concurrent misses are
/// independent; each fetch runs in the calling task and propagates errors and
/// cancellation. Missing or non-emoji documents are not cached as attributes.
///
/// ``documents(ids:now:)`` reads whole documents, for example to download a
/// still frame. Its misses are single-flight: concurrent callers wanting the
/// same ID share one fetch. IDs requested there but not returned are remembered
/// as missing for `missingLifetime`. ``invalidate(id:)`` forgets one ID, for
/// example after a download found its file reference stale.
///
/// Every fetch, whichever method starts it, keeps the requested documents it
/// receives, so attribute and document reads share one cache, one capacity and
/// one reset rule. A successful earlier batch remains cached if a later batch
/// fails. Use one instance per account when access may differ.
public actor CustomEmojiCache {
  private struct Entry {
    var document: TL.Document
    var attribute: TL.DocumentAttributeCustomEmoji?
    var storedAt: Date
  }
  private struct Flight {
    var task: Task<[Int64: TL.Document], any Error>
    /// Calls that want this fetch's documents, and those of them now waiting.
    var holders: Set<UInt64> = []
    var waiting: [UInt64: CheckedContinuation<[Int64: TL.Document], any Error>] = [:]
  }
  private var entries: [Int64: Entry] = [:]
  private var missing: [Int64: Date] = [:]
  private var flights: [UInt64: Flight] = [:]
  private var flightForID: [Int64: UInt64] = [:]
  private var nextToken: UInt64 = 0
  private let lifetime: TimeInterval?
  private let documentLifetime: TimeInterval?
  private let missingLifetime: TimeInterval
  private let capacity: Int
  private let batchSize: Int
  private let fetch: @Sendable ([Int64]) async throws -> [TL.DocumentType]

  /// Creates a cache. Nil lifetime retains attributes until capacity eviction.
  /// Nil document lifetime likewise retains documents for ``documents(ids:now:)``;
  /// file references go stale, so callers that download usually bound it.
  /// Missing lifetime bounds how long an ID ``documents(ids:now:)`` asked for
  /// but did not receive is answered as missing; it must be finite.
  /// Capacity must be positive and counts documents and missing IDs together;
  /// reaching it clears all entries before insertion.
  /// Batch size must be 1...200, Telegram's custom-emoji document request limit.
  public init(
    lifetime: TimeInterval? = nil, documentLifetime: TimeInterval? = nil,
    missingLifetime: TimeInterval = 300, capacity: Int = 10_000, batchSize: Int = 200,
    fetch: @escaping @Sendable ([Int64]) async throws -> [TL.DocumentType]
  ) {
    precondition(lifetime.map { $0 >= 0 } ?? true)
    precondition(documentLifetime.map { $0 >= 0 } ?? true)
    precondition(missingLifetime >= 0 && missingLifetime.isFinite)
    precondition(capacity > 0 && (1...200).contains(batchSize))
    self.lifetime = lifetime
    self.documentLifetime = documentLifetime
    self.missingLifetime = missingLifetime
    self.capacity = capacity
    self.batchSize = batchSize
    self.fetch = fetch
  }

  /// Creates a cache backed by messages.getCustomEmojiDocuments on the supplied client.
  public init(
    api: TLClient, lifetime: TimeInterval? = nil, documentLifetime: TimeInterval? = nil,
    missingLifetime: TimeInterval = 300, capacity: Int = 10_000, batchSize: Int = 200
  ) {
    self.init(
      lifetime: lifetime, documentLifetime: documentLifetime, missingLifetime: missingLifetime,
      capacity: capacity, batchSize: batchSize,
      fetch: { try await api.messages.getCustomEmojiDocuments(documentId: $0) })
  }

  private static func fresh(_ storedAt: Date, _ lifetime: TimeInterval?, now: Date) -> Bool {
    lifetime.map { storedAt.addingTimeInterval($0) > now } ?? true
  }

  private func cached(_ id: Int64, now: Date) -> TL.DocumentAttributeCustomEmoji? {
    guard let entry = entries[id], let attribute = entry.attribute,
      Self.fresh(entry.storedAt, lifetime, now: now)
    else { return nil }
    return attribute
  }

  private func cachedDocument(_ id: Int64, now: Date) -> TL.Document? {
    guard let entry = entries[id], Self.fresh(entry.storedAt, documentLifetime, now: now)
    else { return nil }
    return entry.document
  }

  private func knownMissing(_ id: Int64, now: Date) -> Bool {
    missing[id].map { Self.fresh($0, missingLifetime, now: now) } ?? false
  }

  /// Resolves one attribute, preserving the first custom-emoji attribute in its document.
  /// Missing or non-emoji documents are not cached. Expiry starts at the supplied `now`.
  public func attribute(documentID: Int64, now: Date = Date()) async throws -> TL
    .DocumentAttributeCustomEmoji?
  {
    if let cached = cached(documentID, now: now) { return cached }
    let documents = store(try await fetch([documentID]), requested: [documentID], now: now)
    return documents[documentID].flatMap(Self.attribute)
  }

  /// Returns only fresh cached set references; empty set references are excluded.
  public func cachedSets(documentIDs: [Int64], now: Date = Date()) -> [Int64: TL
    .InputStickerSetType]
  {
    var result: [Int64: TL.InputStickerSetType] = [:]
    for id in documentIDs {
      if let attribute = cached(id, now: now), let set = Self.set(attribute) { result[id] = set }
    }
    return result
  }

  /// Fetches uncached unique IDs in ascending order and sequential batches.
  /// Only requested documents are used. Empty set references are excluded from the result.
  public func sets(documentIDs: [Int64], now: Date = Date()) async throws -> [Int64: TL
    .InputStickerSetType]
  {
    var attributes: [Int64: TL.DocumentAttributeCustomEmoji] = [:]
    var missing: [Int64] = []
    for id in Set(documentIDs).sorted() {
      if let cached = cached(id, now: now) { attributes[id] = cached } else { missing.append(id) }
    }
    for start in stride(from: 0, to: missing.count, by: batchSize) {
      let chunk = Array(missing[start..<min(start + batchSize, missing.count)])
      for (id, document) in store(try await fetch(chunk), requested: chunk, now: now) {
        if let attribute = Self.attribute(document) { attributes[id] = attribute }
      }
    }
    return attributes.compactMapValues(Self.set)
  }

  /// Returns the requested documents Telegram returned, keyed by ID.
  ///
  /// Fresh cached documents and IDs recently found missing are answered without
  /// a request. Other unique IDs are fetched in ascending order and sequential
  /// batches; an ID already being fetched by another call joins that fetch
  /// instead of starting a second one. Requested IDs not returned are remembered
  /// as missing for `missingLifetime`. Expiry starts at the supplied `now` of
  /// the call that starts the fetch.
  ///
  /// The shared fetch runs in its own task, and its errors propagate to every
  /// caller waiting on it. A cancelled caller throws `CancellationError` at once
  /// and leaves the fetch, which is cancelled when no caller wants it any more.
  /// A caller whose earlier batch failed likewise leaves its other fetches.
  public func documents(ids: [Int64], now: Date = Date()) async throws -> [Int64: TL.Document] {
    var result: [Int64: TL.Document] = [:]
    var joined: Set<UInt64> = []
    var unknown: [Int64] = []
    let wanted = Set(ids)
    for id in wanted.sorted() {
      if let document = cachedDocument(id, now: now) {
        result[id] = document
      } else if knownMissing(id, now: now) {
        continue
      } else if let flight = flightForID[id] {
        joined.insert(flight)
      } else {
        unknown.append(id)
      }
    }
    if !unknown.isEmpty { joined.insert(startFlight(unknown, now: now)) }
    guard !joined.isEmpty else { return result }

    let token = nextToken
    nextToken &+= 1
    var tasks: [(flight: UInt64, task: Task<[Int64: TL.Document], any Error>)] = []
    for flight in joined.sorted() {
      guard let task = flights[flight]?.task else { continue }
      flights[flight]?.holders.insert(token)
      tasks.append((flight, task))
    }
    let wantedFlights = joined
    defer { leave(wantedFlights, token: token) }
    let fetched = try await withTaskCancellationHandler {
      try await collect(tasks, token: token, wanted: wanted)
    } onCancel: {
      Task { await self.leave(wantedFlights, token: token) }
    }
    try Task.checkCancellation()
    return result.merging(fetched) { _, new in new }
  }

  private func collect(
    _ tasks: [(flight: UInt64, task: Task<[Int64: TL.Document], any Error>)], token: UInt64,
    wanted: Set<Int64>
  ) async throws -> [Int64: TL.Document] {
    var fetched: [Int64: TL.Document] = [:]
    for (flight, task) in tasks {
      let documents: [Int64: TL.Document]
      if flights[flight] == nil {
        // Ended while this call waited on another fetch.
        documents = try await task.value
      } else {
        documents = try await withCheckedThrowingContinuation { continuation in
          if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
          } else {
            flights[flight]?.waiting[token] = continuation
          }
        }
      }
      for (id, document) in documents where wanted.contains(id) { fetched[id] = document }
    }
    return fetched
  }

  /// Forgets the document, attribute and missing mark kept for one ID.
  /// A fetch already in flight for it still completes and is kept.
  public func invalidate(id: Int64) {
    entries[id] = nil
    missing[id] = nil
  }

  private func startFlight(_ ids: [Int64], now: Date) -> UInt64 {
    let flight = nextToken
    nextToken &+= 1
    let task = Task { try await self.fly(flight, ids: ids, now: now) }
    flights[flight] = Flight(task: task)
    for id in ids { flightForID[id] = flight }
    return flight
  }

  private func fly(_ flight: UInt64, ids: [Int64], now: Date) async throws -> [Int64: TL.Document] {
    let outcome: Result<[Int64: TL.Document], any Error>
    do {
      var found: [Int64: TL.Document] = [:]
      for start in stride(from: 0, to: ids.count, by: batchSize) {
        let chunk = Array(ids[start..<min(start + batchSize, ids.count)])
        let documents = store(try await fetch(chunk), requested: chunk, now: now)
        found.merge(documents) { _, new in new }
        for id in chunk where documents[id] == nil {
          makeRoom(for: id)
          missing[id] = now
        }
      }
      outcome = .success(found)
    } catch {
      outcome = .failure(error)
    }
    let waiting = flights.removeValue(forKey: flight)?.waiting ?? [:]
    for id in ids where flightForID[id] == flight { flightForID[id] = nil }
    for continuation in waiting.values { continuation.resume(with: outcome) }
    return try outcome.get()
  }

  /// A call stops wanting these fetches: it is answered with cancellation if
  /// waiting, and a fetch nobody else wants is cancelled.
  private func leave(_ joined: Set<UInt64>, token: UInt64) {
    for flight in joined {
      guard flights[flight]?.holders.remove(token) != nil else { continue }
      flights[flight]?.waiting.removeValue(forKey: token)?.resume(throwing: CancellationError())
      if flights[flight]?.holders.isEmpty == true { flights[flight]?.task.cancel() }
    }
  }

  /// Keeps the requested documents among `documents` and returns them by ID.
  private func store(_ documents: [TL.DocumentType], requested: [Int64], now: Date) -> [Int64: TL
    .Document]
  {
    var kept: [Int64: TL.Document] = [:]
    for case .document(let document) in documents
    where requested.contains(document.id) && kept[document.id] == nil {
      makeRoom(for: document.id)
      entries[document.id] = Entry(
        document: document, attribute: Self.attribute(document), storedAt: now)
      missing[document.id] = nil
      kept[document.id] = document
    }
    return kept
  }

  private func makeRoom(for id: Int64) {
    if entries.count + missing.count >= capacity {
      entries.removeAll(keepingCapacity: true)
      missing.removeAll(keepingCapacity: true)
    }
  }

  private static func attribute(_ document: TL.Document) -> TL.DocumentAttributeCustomEmoji? {
    for case .documentAttributeCustomEmoji(let attribute) in document.attributes { return attribute }
    return nil
  }

  private static func set(_ attribute: TL.DocumentAttributeCustomEmoji) -> TL.InputStickerSetType? {
    if case .inputStickerSetEmpty = attribute.stickerset { return nil }
    return attribute.stickerset
  }
}
