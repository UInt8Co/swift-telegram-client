import Crypto

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Launch data (`tgWebAppData`) received from a Mini App, with validation.
///
/// Fields are percent-decoded like `URLSearchParams`: `+` becomes a space and `%XX` is decoded
/// as UTF-8. Telegram percent-encodes spaces itself, so the choice only matters for hand-built
/// input.
public struct MiniAppInitData: Sendable, Equatable {
  /// The `user` field.
  public struct User: Sendable, Equatable, Decodable {
    public var id: Int64
    public var firstName: String?
    public var lastName: String?
    public var username: String?
    public var languageCode: String?
    public var isBot: Bool?
    public var isPremium: Bool?

    enum CodingKeys: String, CodingKey {
      case id, username
      case firstName = "first_name"
      case lastName = "last_name"
      case languageCode = "language_code"
      case isBot = "is_bot"
      case isPremium = "is_premium"
    }
  }

  /// The `chat` field.
  public struct Chat: Sendable, Equatable, Decodable {
    public var id: Int64
    public var type: String?
    public var title: String?
    public var username: String?
  }

  /// An Ed25519 public key for third-party validation.
  public struct PublicKey: Sendable, Equatable {
    /// Telegram's production key.
    public static let production = try! PublicKey(
      hex: "e7bf03a2fa4602af4580703d88dda5bb59f32ed8b02a56c187fe7d34caed242d")
    /// Telegram's test-environment key.
    public static let test = try! PublicKey(
      hex: "40055058a4ee38156a06562e52eece92a771bcd8346a8c4615cb7376eddf72ec")

    /// The 32 raw key bytes.
    public let bytes: [UInt8]

    /// Parses 64 hexadecimal characters.
    public init(hex: String) throws {
      guard let bytes = MiniAppInitData.bytes(hex: hex), bytes.count == 32 else {
        throw ParseError.malformed("public key")
      }
      self.bytes = bytes
    }
  }

  /// A malformed launch-data string.
  public enum ParseError: Error, Equatable, Sendable {
    case malformed(String)
    case missing(String)
  }

  /// Decoded key/values as received.
  public var fields: [String: String]
  public var user: User?
  public var chat: Chat?
  public var chatType: String?
  public var chatInstance: String?
  /// `query_id`.
  public var queryID: String?
  /// `chat_join_request_query_id`, as the TL `long` it was issued as. Clients that
  /// print it as an unsigned 64-bit number are read back to the same bit pattern.
  public var chatJoinRequestQueryID: Int64?
  public var startParam: String?
  public var authDate: Date
  public var hash: String
  public var signature: String?

  /// Parses a raw tgWebAppData string; throws on malformed input or missing auth_date/hash.
  public init(raw: String) throws {
    var fields: [String: String] = [:]
    for pair in raw.split(separator: "&", omittingEmptySubsequences: true) {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard let key = Self.decode(String(parts[0])),
        let value = Self.decode(parts.count > 1 ? String(parts[1]) : "")
      else { throw ParseError.malformed("percent-encoding") }
      fields[key] = value
    }
    guard let dateText = fields["auth_date"] else { throw ParseError.missing("auth_date") }
    guard let seconds = Int64(dateText) else { throw ParseError.malformed("auth_date") }
    guard let hash = fields["hash"] else { throw ParseError.missing("hash") }
    func object<T: Decodable>(_ key: String) throws -> T? {
      guard let text = fields[key] else { return nil }
      do { return try JSONDecoder().decode(T.self, from: Data(text.utf8)) }
      catch { throw ParseError.malformed(key) }
    }
    self.fields = fields
    self.user = try object("user")
    self.chat = try object("chat")
    self.chatType = fields["chat_type"]
    self.chatInstance = fields["chat_instance"]
    self.queryID = fields["query_id"]
    self.chatJoinRequestQueryID = fields["chat_join_request_query_id"].flatMap {
      Int64($0) ?? UInt64($0).map { Int64(bitPattern: $0) }
    }
    self.startParam = fields["start_param"]
    self.authDate = Date(timeIntervalSince1970: TimeInterval(seconds))
    self.hash = hash
    self.signature = fields["signature"]
  }

  /// HMAC validation with the bot token. Returns nil when invalid, or when auth_date is older
  /// than maxAge relative to now (or more than 60 s in the future).
  public static func verified(
    _ raw: String, botToken: String, now: Date, maxAge: TimeInterval
  ) -> MiniAppInitData? {
    guard let data = try? MiniAppInitData(raw: raw), data.isFresh(now: now, maxAge: maxAge),
      let received = bytes(hex: data.hash.lowercased())
    else { return nil }
    let secret = HMAC<SHA256>.authenticationCode(
      for: Data(botToken.utf8), using: SymmetricKey(data: Data("WebAppData".utf8)))
    let check = data.checkString(excluding: ["hash"])
    // `isValidAuthenticationCode` compares in constant time.
    guard
      HMAC<SHA256>.isValidAuthenticationCode(
        received, authenticating: Data(check.utf8), using: SymmetricKey(data: Data(secret)))
    else { return nil }
    return data
  }

  /// Ed25519 validation without the token.
  public static func verifiedThirdParty(
    _ raw: String, botID: Int64, publicKey: PublicKey = .production, now: Date,
    maxAge: TimeInterval
  ) -> MiniAppInitData? {
    guard let data = try? MiniAppInitData(raw: raw), data.isFresh(now: now, maxAge: maxAge),
      let signatureText = data.signature, let signature = base64URL(signatureText),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey.bytes)
    else { return nil }
    let message = "\(botID):WebAppData\n" + data.checkString(excluding: ["hash", "signature"])
    guard key.isValidSignature(signature, for: Data(message.utf8)) else { return nil }
    return data
  }

  private func isFresh(now: Date, maxAge: TimeInterval) -> Bool {
    let age = now.timeIntervalSince(authDate)
    return age <= maxAge && age >= -60
  }

  private func checkString(excluding excluded: Set<String>) -> String {
    fields.filter { !excluded.contains($0.key) }
      .sorted { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }
      .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
  }

  private static func decode(_ text: String) -> String? {
    var out: [UInt8] = []
    let input = Array(text.utf8)
    var i = 0
    while i < input.count {
      switch input[i] {
      case UInt8(ascii: "+"):
        out.append(0x20)
        i += 1
      case UInt8(ascii: "%"):
        guard i + 2 < input.count, let hi = hexValue(input[i + 1]),
          let lo = hexValue(input[i + 2])
        else { return nil }
        out.append(hi << 4 | lo)
        i += 3
      default:
        out.append(input[i])
        i += 1
      }
    }
    return String(validating: out, as: UTF8.self)
  }

  private static func hexValue(_ c: UInt8) -> UInt8? {
    switch c {
    case 48...57: c - 48
    case 65...70: c - 55
    case 97...102: c - 87
    default: nil
    }
  }

  fileprivate static func bytes(hex: String) -> [UInt8]? {
    let input = Array(hex.utf8)
    guard input.count % 2 == 0 else { return nil }
    var out: [UInt8] = []
    for i in stride(from: 0, to: input.count, by: 2) {
      guard let hi = hexValue(input[i]), let lo = hexValue(input[i + 1]) else { return nil }
      out.append(hi << 4 | lo)
    }
    return out
  }

  private static func base64URL(_ text: String) -> Data? {
    var s = String(
      text.map { $0 == "-" ? "+" : $0 == "_" ? "/" : $0 })
    while s.count % 4 != 0 { s += "=" }
    return Data(base64Encoded: s)
  }
}
