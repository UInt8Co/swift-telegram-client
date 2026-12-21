import TelegramClient
import TelegramSchema
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite struct CustomEmojiCacheTests {
  @Test func expiredStatusEmojiIsNotDisplayed() {
    let now = Date(timeIntervalSince1970: 100)
    #expect(EmojiStatus.documentID(.emojiStatus(.init(documentId: 8, until: 99)), now: now) == nil)
    #expect(EmojiStatus.documentID(.emojiStatus(.init(documentId: 8, until: 100)), now: now) == nil)
    #expect(EmojiStatus.documentID(.emojiStatus(.init(documentId: 8, until: 101)), now: now) == 8)
    #expect(EmojiStatus.documentID(.emojiStatus(.init(documentId: 8)), now: now) == 8)
    #expect(EmojiStatus.documentID(nil, now: now) == nil)
  }
  @Test func collectibleStatusUsesTheSameExpiryBoundary() {
    var status = TL.EmojiStatusCollectible(
      collectibleId: 1, documentId: 8, title: "Gift", slug: "gift",
      patternDocumentId: 9, centerColor: 0, edgeColor: 0, patternColor: 0, textColor: 0, until: 100)
    let now = Date(timeIntervalSince1970: 100)
    #expect(EmojiStatus.documentID(.emojiStatusCollectible(status), now: now) == nil)
    status.until = 101
    #expect(EmojiStatus.documentID(.emojiStatusCollectible(status), now: now) == 8)
  }

  @Test func batchesSortedUniqueIDsAndReusesAttributes() async throws {
    let fetcher = EmojiFetcher()
    let cache = CustomEmojiCache { try await fetcher.fetch($0) }
    let ids = Array((1...401).reversed()).map(Int64.init) + [1, 401]
    #expect(try await cache.sets(documentIDs: ids).count == 401)
    #expect(await fetcher.calls.map(\.count) == [200, 200, 1])
    #expect(await fetcher.calls.first == Array(1...200).map(Int64.init))
    #expect(try await cache.attribute(documentID: 1)?.alt == "one")
    #expect(await cache.cachedSets(documentIDs: [1, 2]).count == 2)
    #expect(await fetcher.calls.count == 3)
    #expect(await cache.cachedSets(documentIDs: [9_999]).isEmpty)
  }

  @Test func expiryCapacityMissingAndErrorsAreExplicit() async throws {
    let fetcher = EmojiFetcher()
    let now = Date(timeIntervalSince1970: 100)
    let cache = CustomEmojiCache(lifetime: 10, capacity: 1) { try await fetcher.fetch($0) }
    _ = try await cache.attribute(documentID: 1, now: now)
    #expect(await cache.cachedSets(documentIDs: [1], now: now.addingTimeInterval(9)).count == 1)
    #expect(await cache.cachedSets(documentIDs: [1], now: now.addingTimeInterval(10)).isEmpty)
    _ = try await cache.attribute(documentID: 2, now: now)
    #expect(await cache.cachedSets(documentIDs: [1], now: now).isEmpty)
    await fetcher.configure(missing: true)
    #expect(try await cache.attribute(documentID: 3, now: now) == nil)
    #expect(try await cache.attribute(documentID: 3, now: now) == nil)
    await fetcher.configure(fail: true)
    await #expect(throws: CancellationError.self) {
      try await cache.attribute(documentID: 3, now: now)
    }
    await fetcher.configure()
    #expect(try await cache.attribute(documentID: 3, now: now) != nil)
    #expect(await fetcher.calls.count == 6)
  }

  @Test func emptySetAttributesAreCachedButNotReturnedAsSets() async throws {
    let fetcher = EmojiFetcher()
    let cache = CustomEmojiCache { try await fetcher.fetch($0) }
    #expect(try await cache.sets(documentIDs: [0]).isEmpty)
    #expect(try await cache.attribute(documentID: 0) != nil)
    #expect(await fetcher.calls.count == 1)
  }

  @Test func documentsAreBatchedAndShareTheAttributeCache() async throws {
    let fetcher = EmojiFetcher()
    let cache = CustomEmojiCache { try await fetcher.fetch($0) }
    let ids = Array((1...201).reversed()).map(Int64.init) + [1]
    let documents = try await cache.documents(ids: ids)
    #expect(documents.count == 201 && documents[9_999] == nil)
    #expect(documents[7]?.id == 7 && documents[7]?.dcId == 1)
    #expect(await fetcher.calls.map(\.count) == [200, 1])
    // Documents fetched for attributes are kept, and the other way round.
    #expect(try await cache.attribute(documentID: 5)?.alt == "one")
    #expect(try await cache.sets(documentIDs: [300]).count == 1)
    #expect(try await cache.documents(ids: [1, 300]).count == 2)
    #expect(await fetcher.calls.count == 3)
  }

  @Test func missingDocumentsAreRememberedForABoundedTime() async throws {
    let fetcher = EmojiFetcher()
    let now = Date(timeIntervalSince1970: 100)
    let cache = CustomEmojiCache(missingLifetime: 10) { try await fetcher.fetch($0) }
    await fetcher.configure(missing: true)
    #expect(try await cache.documents(ids: [1], now: now).isEmpty)
    await fetcher.configure()
    #expect(try await cache.documents(ids: [1], now: now.addingTimeInterval(9)).isEmpty)
    #expect(await fetcher.calls.count == 1)
    // Attribute reads keep their behaviour: a missing mark does not answer them.
    #expect(try await cache.attribute(documentID: 2, now: now) != nil)
    #expect(try await cache.documents(ids: [1], now: now.addingTimeInterval(10)).count == 1)
    #expect(await fetcher.calls.count == 3)
  }

  @Test func documentLifetimeAndInvalidationForceAnotherFetch() async throws {
    let fetcher = EmojiFetcher()
    let now = Date(timeIntervalSince1970: 100)
    let cache = CustomEmojiCache(lifetime: nil, documentLifetime: 10) { try await fetcher.fetch($0) }
    _ = try await cache.documents(ids: [1], now: now)
    _ = try await cache.documents(ids: [1], now: now.addingTimeInterval(9))
    #expect(await fetcher.calls.count == 1)
    _ = try await cache.documents(ids: [1], now: now.addingTimeInterval(10))
    #expect(await fetcher.calls.count == 2)
    // Attributes outlive the document lifetime.
    #expect(await cache.cachedSets(documentIDs: [1], now: now.addingTimeInterval(100)).count == 1)
    await cache.invalidate(id: 1)
    #expect(await cache.cachedSets(documentIDs: [1], now: now).isEmpty)
    _ = try await cache.documents(ids: [1], now: now)
    #expect(await fetcher.calls.count == 3)
    await fetcher.configure(missing: true)
    await cache.invalidate(id: 2)
    _ = try await cache.documents(ids: [2], now: now)
    await cache.invalidate(id: 2)
    _ = try await cache.documents(ids: [2], now: now)
    #expect(await fetcher.calls.count == 5)
  }

  @Test func missingMarksShareTheCapacity() async throws {
    let fetcher = EmojiFetcher()
    let cache = CustomEmojiCache(capacity: 2) { try await fetcher.fetch($0) }
    await fetcher.configure(missing: true)
    _ = try await cache.documents(ids: [1, 2])
    _ = try await cache.documents(ids: [1, 2])
    #expect(await fetcher.calls.count == 1)
    await fetcher.configure()
    _ = try await cache.documents(ids: [3])
    _ = try await cache.documents(ids: [1])
    #expect(await fetcher.calls.count == 3)
  }

  @Test func concurrentDocumentReadsShareOneFetch() async throws {
    let gate = GatedFetcher()
    let cache = CustomEmojiCache { try await gate.fetch($0) }
    let first = Task { try await cache.documents(ids: [1, 2]) }
    await gate.waitForCalls(1)
    let second = Task { try await cache.documents(ids: [2, 3]) }
    await gate.waitForCalls(2)
    #expect(await gate.calls == [[1, 2], [3]])
    await gate.release()
    let (a, b) = try await (first.value, second.value)
    #expect(Set(a.keys) == [1, 2] && Set(b.keys) == [2, 3])
    #expect(await gate.calls.count == 2)
  }

  @Test func sharedFetchErrorsReachEveryWaiter() async throws {
    let gate = GatedFetcher()
    let cache = CustomEmojiCache { try await gate.fetch($0) }
    let first = Task { try await cache.documents(ids: [1]) }
    await gate.waitForCalls(1)
    // The second caller joins the fetch for 1 before it starts its own for 2.
    let second = Task { try await cache.documents(ids: [1, 2]) }
    await gate.waitForCalls(2)
    await gate.release(failing: [1])
    await #expect(throws: Failure.self) { try await first.value }
    await #expect(throws: Failure.self) { try await second.value }
    _ = try await cache.documents(ids: [1])
    #expect(await gate.calls == [[1], [2], [1]])
  }

  @Test func theLastCancelledWaiterCancelsTheFetch() async throws {
    let gate = GatedFetcher()
    let cache = CustomEmojiCache { try await gate.fetch($0) }
    let first = Task { try await cache.documents(ids: [1]) }
    await gate.waitForCalls(1)
    let second = Task { try await cache.documents(ids: [1, 2]) }
    await gate.waitForCalls(2)
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    #expect(await gate.cancelled.isEmpty)
    second.cancel()
    await #expect(throws: CancellationError.self) { try await second.value }
    await gate.waitForCancellations(2)
    #expect(await gate.cancelled.sorted { $0[0] < $1[0] } == [[1], [2]])
  }
}

private actor EmojiFetcher {
  var calls: [[Int64]] = []
  var missing = false
  var fail = false
  func configure(missing: Bool = false, fail: Bool = false) {
    self.missing = missing
    self.fail = fail
  }
  func fetch(_ ids: [Int64]) throws -> [TL.DocumentType] {
    calls.append(ids)
    if fail { throw CancellationError() }
    if missing { return [] }
    // Unrequested documents must never populate the cache.
    return (ids + [9_999]).map { id in
      let set: TL.InputStickerSetType =
        id == 0 ? .inputStickerSetEmpty(.init()) : .inputStickerSetID(.init(id: id, accessHash: 1))
      return .document(
        .init(
          id: id, accessHash: 1, fileReference: Data(), date: 1,
          mimeType: "image/webp", size: 1, dcId: 1,
          attributes: [
            .documentAttributeCustomEmoji(.init(alt: "one", stickerset: set)),
            .documentAttributeCustomEmoji(.init(alt: "two", stickerset: set)),
          ]))
    }
  }
}

private struct Failure: Error {}

/// Holds every fetch until released, so concurrent callers overlap.
private actor GatedFetcher {
  var calls: [[Int64]] = []
  var cancelled: [[Int64]] = []
  private var released = false
  private var failing: Set<Int64> = []
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func waitForCalls(_ count: Int) async {
    while calls.count < count { await Task.yield() }
  }

  func waitForCancellations(_ count: Int) async {
    while cancelled.count < count { await Task.yield() }
  }

  /// Lets held and later fetches finish; a fetch for `failing` IDs throws once.
  func release(failing: Set<Int64> = []) {
    self.failing = failing
    released = true
    for continuation in waiting { continuation.resume() }
    waiting = []
  }

  func fetch(_ ids: [Int64]) async throws -> [TL.DocumentType] {
    calls.append(ids)
    await withTaskCancellationHandler {
      while !released && !Task.isCancelled {
        await withCheckedContinuation { waiting.append($0) }
      }
    } onCancel: {
      Task { await self.wake(cancelling: ids) }
    }
    if Task.isCancelled { throw CancellationError() }
    if !failing.isDisjoint(with: ids) {
      failing.subtract(ids)
      throw Failure()
    }
    return ids.map { id in
      .document(
        .init(
          id: id, accessHash: 1, fileReference: Data(), date: 1, mimeType: "image/webp", size: 1,
          dcId: 1,
          attributes: [
            .documentAttributeCustomEmoji(
              .init(alt: "x", stickerset: .inputStickerSetID(.init(id: id, accessHash: 1))))
          ]))
    }
  }

  /// A cancelled fetch stops waiting; the others keep waiting for `release`.
  private func wake(cancelling ids: [Int64]) {
    cancelled.append(ids)
    // Every waiter wakes; those not cancelled wait again.
    let resumed = waiting
    waiting = []
    for continuation in resumed { continuation.resume() }
  }
}
