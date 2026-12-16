import MTProtoClientKit
import TelegramSchema

/// A bot's answer to a join-request query (`updateBotChatInviteRequester.query_id`).
public enum JoinRequestQueryAnswer: Sendable, Equatable {
  /// Approve the join request.
  case approve
  /// Decline the join request.
  case decline
  /// Leave the request pending in the chat's queue.
  case queue
  /// Ask the requester to complete a Mini App at this URL first.
  case webApp(url: String)

  /// The TL result for `bots.setJoinChatResults`.
  public var result: TL.JoinChatBotResultType {
    switch self {
    case .approve: .joinChatBotResultApproved(.init())
    case .decline: .joinChatBotResultDeclined(.init())
    case .queue: .joinChatBotResultQueued(.init())
    case .webApp(let url): .joinChatBotResultWebView(.init(url: url))
    }
  }
}

/// RPC error messages meaning a join query can no longer be answered.
///
/// `QUERY_ID_INVALID` is Telegram's generic error for a bot query ID that is unknown or has
/// expired (the same message answers callback and inline queries). Telegram's public schema
/// documents no error list for `bots.setJoinChatResults`, so only this generic one is
/// recognized.
public enum JoinRequestQueryFailure: String, Error, Equatable, Sendable, CaseIterable,
  CustomStringConvertible
{
  /// The query ID is unknown or expired.
  case queryIDInvalid = "QUERY_ID_INVALID"

  /// Recognizes this fact itself or an RPC error with a matching message, regardless of code.
  public init?(_ error: any Error) {
    if let fact = error as? Self { self = fact }
    else if let rpc = error as? MTProtoRPCError { self.init(errorMessage: rpc.message) }
    else { return nil }
  }

  /// Recognizes an exact RPC message.
  public init?(errorMessage: String) { self.init(rawValue: errorMessage) }

  /// The exact RPC message, suitable for logs.
  public var description: String { rawValue }
}

/// Immediate join-query extraction at push intake.
public enum JoinRequestQueries {
  /// The join requests in a push that carry a guard-bot `query_id`.
  ///
  /// Extract them at push intake, ahead of any per-chat ordering, so earlier work in the
  /// request's chat does not consume Telegram's ten-second answer window. Requests without
  /// a `query_id` (the bot is not the chat's guard bot, or the requester's client predates
  /// guard bots) are left to ordinary update handling.
  public static func from(_ container: TL.UpdatesType) -> [TL.UpdateBotChatInviteRequester] {
    let updates: [TL.UpdateType]
    switch container {
    case .updates(let value): updates = value.updates
    case .updatesCombined(let value): updates = value.updates
    case .updateShort(let value): updates = [value.update]
    default: return []
    }
    return updates.compactMap { update in
      if case .updateBotChatInviteRequester(let request) = update, request.queryId != nil { return request }
      return nil
    }
  }
}
