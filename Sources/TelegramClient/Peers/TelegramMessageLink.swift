#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// A link to one message in a channel or supergroup, as Telegram's Copy Link writes it.
///
/// Public links name the chat by username (`t.me/<username>/<id>`, `t.me/s/<username>/<id>`,
/// `tg://resolve?domain=<username>&post=<id>`); private links name it by id
/// (`t.me/c/<channel>/<id>`, `tg://privatepost?channel=<channel>&post=<id>`), which only a
/// member can open. A forum topic sits between chat and message (`t.me/<username>/<topic>/<id>`)
/// or in a `thread` parameter; a comment under a channel post is a `comment` parameter naming
/// the comment's id in the channel's discussion group. Other parameters (`single`, `t`) do not
/// change which message is meant and are ignored.
public struct TelegramMessageLink: Hashable, Sendable {
  /// The chat a message link names.
  public enum Chat: Hashable, Sendable {
    /// A lowercase public username.
    case username(String)
    /// A positive channel or supergroup id, without the Bot API's `-100` prefix.
    case channel(Int64)
  }

  public var chat: Chat
  /// The linked message in `chat`. For a comment link, the channel post commented on.
  public var messageID: Int32
  /// The forum topic or comment thread the link names, if any.
  public var threadID: Int32?
  /// A comment's message id in the discussion group of `chat`, for a comment link.
  public var commentID: Int32?

  public init(chat: Chat, messageID: Int32, threadID: Int32? = nil, commentID: Int32? = nil) {
    self.chat = chat
    self.messageID = messageID
    self.threadID = threadID
    self.commentID = commentID
  }

  /// Parses one link, surrounding whitespace allowed. Schemeless web links default to HTTPS.
  /// Returns nil for anything that is not exactly one message link, including malformed or
  /// non-positive ids, repeated parameters and links to a chat without a message.
  public init?(_ value: String) {
    var input = String(
      value.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
    guard !input.isEmpty, !input.contains(where: \.isWhitespace) else { return nil }
    if input.hasPrefix("//") { input = "https:" + input }
    if !input.contains("://") { input = "https://" + input }
    guard let components = URLComponents(string: input),
      components.user == nil, components.password == nil, components.port == nil
    else { return nil }
    var query: [String: String] = [:]
    for item in components.queryItems ?? [] {
      let name = item.name.lowercased()
      guard query[name] == nil else { return nil }
      query[name] = item.value ?? ""
    }
    var thread: Int32?
    if let value = query["thread"] {
      guard let id = Self.positive(value, as: Int32.self) else { return nil }
      thread = id
    }
    var comment: Int32?
    if let value = query["comment"] {
      guard let id = Self.positive(value, as: Int32.self) else { return nil }
      comment = id
    }
    let scheme = components.scheme?.lowercased()
    let host = components.host?.lowercased()
    let chat: Chat
    let message: Int32
    switch scheme {
    case "tg":
      guard components.path.isEmpty, let post = query["post"],
        let id = Self.positive(post, as: Int32.self)
      else { return nil }
      if host == "resolve", let domain = query["domain"],
        let name = TelegramUsername.normalized(domain)
      {
        chat = .username(name)
      } else if host == "privatepost", let value = query["channel"],
        let channel = Self.positive(value, as: Int64.self)
      {
        chat = .channel(channel)
      } else {
        return nil
      }
      message = id
    case "http", "https":
      guard ["t.me", "telegram.me", "www.t.me", "www.telegram.me"].contains(host ?? "")
      else { return nil }
      var parts = components.path.split(separator: "/", omittingEmptySubsequences: false)
        .map(String.init)
      if parts.first == "" { parts.removeFirst() }
      if parts.last == "", parts.count > 1 { parts.removeLast() }
      guard !parts.isEmpty, !parts.contains("") else { return nil }
      if parts[0].lowercased() == "c" {
        guard parts.count >= 2, let channel = Self.positive(parts[1], as: Int64.self)
        else { return nil }
        chat = .channel(channel)
        parts.removeFirst(2)
      } else {
        if parts[0].lowercased() == "s" { parts.removeFirst() }
        guard let first = parts.first, !TelegramLink.reservedRoutes.contains(first.lowercased()),
          let name = TelegramUsername.normalized(first)
        else { return nil }
        chat = .username(name)
        parts.removeFirst()
      }
      let ids = parts.map { Self.positive($0, as: Int32.self) }
      guard (1...2).contains(ids.count), let last = ids.last, let id = last else { return nil }
      if ids.count == 2 {
        guard let topic = ids[0], thread == nil || thread == topic else { return nil }
        thread = topic
      }
      message = id
    default:
      return nil
    }
    self.init(chat: chat, messageID: message, threadID: thread, commentID: comment)
  }

  /// A positive ASCII-decimal id, or nil for signs, other digits and overflow.
  private static func positive<T: FixedWidthInteger>(_ value: String, as: T.Type) -> T? {
    guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
      let id = T(value), id > 0
    else { return nil }
    return id
  }
}
