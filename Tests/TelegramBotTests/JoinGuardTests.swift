import Crypto
import MTProtoClientKit
import TelegramBot
import TelegramRichText
import TelegramSchema
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite struct JoinGuardTests {
  static let now = Date(timeIntervalSince1970: 1_700_000_100)
  static let token = "123456:TEST-TOKEN"
  static let userJSON = #"{"id":42,"first_name":"Ann Lee","username":"ann","language_code":"en","is_bot":false}"#
  static let chatJSON = #"{"id":-100123,"type":"supergroup","title":"G"}"#

  static func encode(_ s: String) -> String {
    var out = ""
    for b in s.utf8 {
      if (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45
        || b == 95 || b == 46
      {
        out.append(Character(UnicodeScalar(b)))
      } else {
        out += "%" + String(b, radix: 16, uppercase: true).leftPadded
      }
    }
    return out
  }

  static func fields() -> [String: String] {
    [
      "auth_date": "1700000000", "user": userJSON, "chat": chatJSON, "chat_type": "supergroup",
      "chat_instance": "99", "query_id": "AAH", "chat_join_request_query_id": "777",
      "start_param": "x y",
    ]
  }

  static func raw(_ f: [String: String], extra: [String: String] = [:]) -> String {
    var all = f
    for (k, v) in extra { all[k] = v }
    return all.sorted { $0.key > $1.key }.map { "\($0.key)=\(encode($0.value))" }
      .joined(separator: "&")
  }

  static func checkString(_ f: [String: String]) -> String {
    f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
  }

  static func swap(_ s: String, _ a: String, _ b: String) -> String {
    let parts = s.split(separator: a, omittingEmptySubsequences: false)
    precondition(parts.count == 2)
    return parts[0] + b + parts[1]
  }

  static func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String($0, radix: 16).leftPadded }.joined()
  }

  static func signedRaw() -> String {
    let secret = HMAC<SHA256>.authenticationCode(
      for: Data(token.utf8), using: SymmetricKey(data: Data("WebAppData".utf8)))
    let mac = HMAC<SHA256>.authenticationCode(
      for: Data(checkString(fields()).utf8), using: SymmetricKey(data: Data(secret)))
    return raw(fields(), extra: ["hash": hex(mac)])
  }

  @Test func pushedJoinQueriesAreOnlyGuardRequests() {
    func request(_ queryID: Int64?) -> TL.UpdateType {
      .updateBotChatInviteRequester(
        .init(
          peer: .peerChannel(.init(channelId: 5)), date: 1, userId: 7, about: "",
          invite: .chatInvitePublicJoinRequests(.init()), qts: 1, queryId: queryID))
    }
    let push = TL.UpdatesType.updates(
      .init(updates: [request(nil), request(9), .updateBotStopped(.init(userId: 7, date: 1, stopped: true, qts: 2))],
        users: [], chats: [], date: 1, seq: 0))
    #expect(JoinRequestQueries.from(push).map(\.queryId) == [9])
    #expect(JoinRequestQueries.from(.updateShort(.init(update: request(3), date: 1))).map(\.queryId) == [3])
    #expect(JoinRequestQueries.from(.updatesTooLong(.init())).isEmpty)
  }

  @Test func answersMapToTL() {
    #expect(JoinRequestQueryAnswer.approve.result == .joinChatBotResultApproved(.init()))
    #expect(JoinRequestQueryAnswer.decline.result == .joinChatBotResultDeclined(.init()))
    #expect(JoinRequestQueryAnswer.queue.result == .joinChatBotResultQueued(.init()))
    #expect(
      JoinRequestQueryAnswer.webApp(url: "https://a.b/c").result
        == .joinChatBotResultWebView(.init(url: "https://a.b/c")))
  }

  @Test func webAppButtonShape() {
    let button = RichButton.webApp("Verify", url: "https://a.b", style: .primary)
    #expect(button.pageButton.type == .inlineButtonTypeWebView(.init(url: "https://a.b")))
    #expect(button.pageButton.text == Text("Verify").richText)
    #expect(button.pageButton.style == .init(bgPrimary: true))
  }

  @Test func failureRecognition() {
    #expect(JoinRequestQueryFailure(errorMessage: "QUERY_ID_INVALID") == .queryIDInvalid)
    #expect(JoinRequestQueryFailure(errorMessage: "OTHER") == nil)
    #expect(JoinRequestQueryFailure(JoinRequestQueryFailure.queryIDInvalid) == .queryIDInvalid)
    #expect(JoinRequestQueryFailure.queryIDInvalid.description == "QUERY_ID_INVALID")
  }

  @Test func parsesFields() throws {
    let data = try MiniAppInitData(raw: Self.raw(Self.fields(), extra: ["hash": "ab"]))
    #expect(data.user?.id == 42)
    #expect(data.user?.username == "ann")
    #expect(data.user?.languageCode == "en")
    #expect(data.user?.isBot == false)
    #expect(data.chat?.id == -100123)
    #expect(data.chat?.type == "supergroup")
    #expect(data.chatType == "supergroup")
    #expect(data.chatInstance == "99")
    #expect(data.queryID == "AAH")
    #expect(data.chatJoinRequestQueryID == 777)
    #expect(data.startParam == "x y")
    #expect(data.authDate == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(data.hash == "ab")
    #expect(try MiniAppInitData(raw: "a=b+c&auth_date=1&hash=h").fields["a"] == "b c")
  }

  @Test func joinQueryIDKeepsItsBitPatternWhenPrintedUnsigned() throws {
    let signed = try MiniAppInitData(raw: "chat_join_request_query_id=-2&auth_date=1&hash=h")
    let unsigned = try MiniAppInitData(raw: "chat_join_request_query_id=18446744073709551614&auth_date=1&hash=h")
    #expect(signed.chatJoinRequestQueryID == -2)
    #expect(unsigned.chatJoinRequestQueryID == -2)
  }

  @Test func rejectsMalformed() {
    #expect(throws: (any Error).self) { try MiniAppInitData(raw: "hash=a") }
    #expect(throws: (any Error).self) { try MiniAppInitData(raw: "auth_date=1") }
    #expect(throws: (any Error).self) { try MiniAppInitData(raw: "auth_date=1&hash=a&user=%7B") }
    #expect(throws: (any Error).self) { try MiniAppInitData(raw: "auth_date=1&hash=a%zz") }
  }

  @Test func hmacVerification() throws {
    let raw = Self.signedRaw()
    let ok = MiniAppInitData.verified(raw, botToken: Self.token, now: Self.now, maxAge: 600)
    #expect(ok?.user?.id == 42)
    #expect(MiniAppInitData.verified(raw, botToken: "other", now: Self.now, maxAge: 600) == nil)
    let tampered = Self.swap(raw, "query_id=AAH", "query_id=AAI")
    #expect(
      MiniAppInitData.verified(tampered, botToken: Self.token, now: Self.now, maxAge: 600) == nil)
    #expect(
      MiniAppInitData.verified(
        raw, botToken: Self.token, now: Self.now.addingTimeInterval(1000), maxAge: 600) == nil)
    #expect(
      MiniAppInitData.verified(
        raw, botToken: Self.token, now: Self.now.addingTimeInterval(-200), maxAge: 600) == nil)
  }

  @Test func ed25519Verification() throws {
    let key = Curve25519.Signing.PrivateKey()
    let publicKey = try MiniAppInitData.PublicKey(hex: Self.hex(key.publicKey.rawRepresentation))
    let message = "555:WebAppData\n" + Self.checkString(Self.fields())
    let sig = try key.signature(for: Data(message.utf8))
    let b64 = String(
      Data(sig).base64EncodedString().compactMap { c -> Character? in
        c == "+" ? "-" : c == "/" ? "_" : c == "=" ? nil : c
      })
    let raw = Self.raw(Self.fields(), extra: ["hash": "ignored", "signature": b64])
    #expect(
      MiniAppInitData.verifiedThirdParty(
        raw, botID: 555, publicKey: publicKey, now: Self.now, maxAge: 600)?.user?.id == 42)
    #expect(
      MiniAppInitData.verifiedThirdParty(
        raw, botID: 556, publicKey: publicKey, now: Self.now, maxAge: 600) == nil)
    #expect(
      MiniAppInitData.verifiedThirdParty(raw, botID: 555, now: Self.now, maxAge: 600) == nil)
    #expect(
      MiniAppInitData.verifiedThirdParty(
        raw, botID: 555, publicKey: publicKey, now: Self.now.addingTimeInterval(1000),
        maxAge: 600) == nil)
    #expect(throws: (any Error).self) { try MiniAppInitData.PublicKey(hex: "zz") }
    #expect(MiniAppInitData.PublicKey.production != .test)
  }
}

extension String {
  fileprivate var leftPadded: String { count < 2 ? "0" + self : self }
}
