#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import TelegramArchive
import TelegramSchema
import Testing

@Suite struct ArchiveRetainedLayerTests {
  private static func word(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }

  /// Rewrites the boxed `part` inside `whole` to carry an earlier constructor.
  private static func legacy(_ whole: Data, part: some TLEncodable, constructor: UInt32) throws -> Data {
    var bytes = [UInt8](whole)
    let needle = [UInt8](part.tlSerialized())
    let start = try #require((0...bytes.count - needle.count).first { bytes[$0..<$0 + needle.count].elementsEqual(needle) })
    bytes.replaceSubrange(start..<start + 4, with: word(constructor))
    return Data(bytes)
  }

  @Test func layer231ReplyHeaderDecodesWithoutRenumberingEqualData() throws {
    let header = TL.MessageReplyHeaderType.messageReplyHeader(.init(replyToMsgId: 5, quoteText: "quoted"))
    // The message ID is the same word as the legacy constructor and must survive.
    let message = TL.MessageType.message(TL.Message(id: Int32(bitPattern: 0x1b97_dd66), peerId: .peerChat(.init(chatId: 1)),
                            replyTo: header, date: 1, message: "text"))
    let old = try Self.legacy(message.tlSerialized(), part: header, constructor: 0x1b97_dd66)
    #expect(throws: TLError.self) { try TL.MessageType(tlData: old) }
    #expect(try TL.MessageType(retainedTL: old) == message)
  }

  @Test func everyNestedLegacyConstructorIsRenumbered() throws {
    let first = TL.ChatType.channel(.init(id: 1, title: "one", photo: .chatPhotoEmpty(.init()), date: 1))
    let second = TL.ChatType.channel(.init(id: 2, title: "two", photo: .chatPhotoEmpty(.init()), date: 2))
    let chats = [first, second]
    var old = try Self.legacy(chats.tlSerialized(), part: first, constructor: 0xd49f_34c6)
    old = try Self.legacy(old, part: second, constructor: 0xd49f_34c6)
    #expect(try [TL.ChatType](retainedTL: old) == chats)
  }

  @Test func unknownConstructorsStillFail() throws {
    let header = TL.MessageReplyHeaderType.messageReplyHeader(.init(replyToMsgId: 5))
    let unknown = try Self.legacy(header.tlSerialized(), part: header, constructor: 0xdead_beef)
    #expect(throws: TLError.self) { try TL.MessageReplyHeaderType(retainedTL: unknown) }
  }

  @Test func legacyConstructorsMapToCurrentLayer() {
    let current: Set<UInt32> = [TL.Channel.tlConstructorID, TL.ChannelFull.tlConstructorID, TL.InputReplyToMessage.tlConstructorID,
                  TL.MessageReplyHeader.tlConstructorID, TL.UserFull.tlConstructorID, TL.Wallet.NftItem.tlConstructorID,
                  TL.CommunityFull.tlConstructorID, TL.DraftMessage.tlConstructorID, TL.DraftMessageEmpty.tlConstructorID,
                  TL.MessageActionGramTransfer.tlConstructorID, TL.Messages.ForumTopics.tlConstructorID,
                  TL.PeerSettings.tlConstructorID, TL.StarGiftUnique.tlConstructorID, TL.UpdateChannelTooLong.tlConstructorID,
                  TL.Updates.ChannelDifference.tlConstructorID, TL.Updates.ChannelDifferenceTooLong.tlConstructorID,
                  TL.Messages.SponsoredMessages.tlConstructorID, TL.WalletStakingInfo.tlConstructorID]
    #expect(Set(TLArchive.legacyConstructors.values) == current)
    #expect(Set(TLArchive.legacyConstructors.keys).isDisjoint(with: current))
  }

  @Test func allShippedLayer231LayoutsDecode() throws {
    func check<T: TLEncodable & TLDecodable & Equatable>(_ value: T, old: UInt32) throws {
      let bytes = try Self.legacy(value.tlSerialized(), part: value, constructor: old)
      #expect(try TLArchive.decode(T.self, from: bytes) == value)
    }
    try check(TL.Channel(id: 1, title: "one", photo: .chatPhotoEmpty(.init()), date: 1), old: 0xd49f_34c6)
    try check(TL.ChannelFull(id: 1, about: "About", readInboxMaxId: 0, readOutboxMaxId: 0,
      unreadCount: 0, chatPhoto: .photoEmpty(.init(id: 1)), notifySettings: .init(), botInfo: [], pts: 1), old: 0xa04e_8d3a)
    try check(TL.InputReplyToMessage(replyToMsgId: 1, quoteText: "quoted"), old: 0x3bd4_b7c2)
    try check(TL.MessageReplyHeader(replyToMsgId: 1, quoteText: "quoted"), old: 0x1b97_dd66)
    try check(TL.UserFull(id: 1, settings: .init(), notifySettings: .init(), commonChatsCount: 0), old: 0x06cb_e645)
    try check(TL.Wallet.NftItem(address: "item", ownerAddress: "owner", index: "1"), old: 0x3441_fd1c)
  }

  @Test func allShippedLayer233LayoutsDecode() throws {
    func check<T: TLEncodable & TLDecodable & Equatable>(_ value: T, old: UInt32) throws {
      let bytes = try Self.legacy(value.tlSerialized(), part: value, constructor: old)
      #expect(throws: TLError.self) { try T(tlData: bytes) }
      #expect(try TLArchive.decode(T.self, from: bytes) == value)
    }
    try check(TL.CommunityFull(id: 1, about: "About", chatPhoto: .photoEmpty(.init(id: 1)), linkedPeers: []),
      old: 0xcbb7_a507)
    try check(TL.DraftMessage(message: "draft", date: 1), old: 0x60fe_3294)
    try check(TL.DraftMessageEmpty(date: 1), old: 0x1b0c_841a)
    try check(TL.MessageActionGramTransfer(amount: 1, peerAddress: "peer", transactionId: "tx"), old: 0x9329_ea33)
    try check(TL.Messages.ForumTopics(count: 0, topics: [], messages: [], chats: [], users: [], pts: 1),
      old: 0x3676_17d3)
    try check(TL.PeerSettings(reportSpam: true), old: 0xf477_41f7)
    try check(TL.StarGiftUnique(id: 1, giftId: 2, title: "Gift", slug: "gift-1", num: 1, attributes: [],
      availabilityIssued: 1, availabilityTotal: 10), old: 0x85f0_a9cd)
    try check(TL.UpdateChannelTooLong(channelId: 7, pts: 100), old: 0x108d_941f)
    try check(TL.Updates.ChannelDifference(pts: 1, newMessages: [], otherUpdates: [], chats: [], users: []),
      old: 0x2064_674e)
  }

  @Test func allShippedLayer234LayoutsDecode() throws {
    func check<T: TLEncodable & TLDecodable & Equatable>(_ value: T, old: UInt32) throws {
      let bytes = try Self.legacy(value.tlSerialized(), part: value, constructor: old)
      #expect(throws: TLError.self) { try T(tlData: bytes) }
      #expect(try TLArchive.decode(T.self, from: bytes) == value)
    }
    try check(TL.UserFull(id: 1, settings: .init(), notifySettings: .init(), commonChatsCount: 0),
      old: 0xb90c_2afd)
    try check(TL.Messages.SponsoredMessages(messages: [], chats: [], users: []),
      old: 0xffda_656d)
  }

  @Test func allShippedLayer236LayoutsDecode() throws {
    func check<T: TLEncodable & TLDecodable & Equatable>(_ value: T, old: UInt32) throws {
      let bytes = try Self.legacy(value.tlSerialized(), part: value, constructor: old)
      #expect(throws: TLError.self) { try T(tlData: bytes) }
      #expect(try TLArchive.decode(T.self, from: bytes) == value)
    }
    try check(TL.UpdateChannelTooLong(channelId: 7, pts: 100), old: 0x0f4e_4e5a)
    try check(TL.WalletStakingInfo(apr: 4.5, staked: 1, available: 2, pendingTon: 3, roundClosesAt: 4),
      old: 0x77f3_6bf3)
  }

  @Test func fixedHistoricalReplyHeaderBytesDecode() throws {
    // Layer 231: flags=16 (reply_to_msg_id), reply_to_msg_id=5.
    let bytes = Data([0x66, 0xdd, 0x97, 0x1b, 0x10, 0, 0, 0, 5, 0, 0, 0])
    #expect(try TL.MessageReplyHeader(retainedTL: bytes) == TL.MessageReplyHeader(replyToMsgId: 5))
    #expect(throws: TLError.self) { try TL.MessageReplyHeader(tlData: bytes) }
  }
}
