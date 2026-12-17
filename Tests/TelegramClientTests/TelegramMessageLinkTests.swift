import TelegramClient
import Testing

@Suite struct TelegramMessageLinkTests {
  @Test func publicLinks() {
    let post = TelegramMessageLink(chat: .username("example"), messageID: 123)
    for link in [
      "https://t.me/Example/123", " t.me/example/123\n", "telegram.me/EXAMPLE/123",
      "https://www.t.me/example/123/", "https://t.me/s/example/123", "//t.me/example/123",
      "https://t.me/example/123?single", "https://t.me/example/123?t=15",
      "tg://resolve?domain=Example&post=123",
    ] {
      #expect(TelegramMessageLink(link) == post, "\(link)")
    }
  }

  @Test func privateLinks() {
    let post = TelegramMessageLink(chat: .channel(1_234_567_890), messageID: 42)
    for link in [
      "https://t.me/c/1234567890/42", "t.me/C/1234567890/42?single",
      "tg://privatepost?channel=1234567890&post=42",
    ] {
      #expect(TelegramMessageLink(link) == post, "\(link)")
    }
  }

  @Test func topicsAndComments() {
    #expect(
      TelegramMessageLink("https://t.me/example/7/123")
        == .init(chat: .username("example"), messageID: 123, threadID: 7))
    #expect(
      TelegramMessageLink("https://t.me/c/100/7/123?thread=7")
        == .init(chat: .channel(100), messageID: 123, threadID: 7))
    #expect(
      TelegramMessageLink("https://t.me/example/123?thread=7")
        == .init(chat: .username("example"), messageID: 123, threadID: 7))
    #expect(
      TelegramMessageLink("https://t.me/example/123?comment=456")
        == .init(chat: .username("example"), messageID: 123, commentID: 456))
    #expect(
      TelegramMessageLink("tg://resolve?domain=example&post=123&comment=456&thread=9")
        == .init(chat: .username("example"), messageID: 123, threadID: 9, commentID: 456))
  }

  @Test(arguments: [
    "", "example", "https://t.me/example", "https://t.me/example/", "https://t.me/c/100",
    "https://t.me/c/100/", "https://t.me/example/0", "https://t.me/example/-1",
    "https://t.me/example/+1", "https://t.me/example/2147483648", "https://t.me/example/１２",
    "https://t.me/example/1/2/3", "https://t.me/example//1", "https://t.me/example/abc",
    "https://t.me/c/0/1", "https://t.me/c/-100/1", "https://t.me/c/name/1",
    "https://t.me/joinchat/1", "https://t.me/addstickers/1", "https://t.me/+invite/1",
    "https://t.me/_bad/1", "https://t.me/s/1", "https://t.me/example/7/123?thread=8",
    "https://t.me/example/1?comment=0", "https://t.me/example/1?comment=x",
    "https://t.me/example/1?thread=1&thread=1", "https://example.com/example/1",
    "https://t.me.evil.example/example/1", "https://user@t.me/example/1",
    "https://t.me:8443/example/1", "ftp://t.me/example/1", "t.me/example/1 t.me/example/2",
    "tg://resolve?domain=example", "tg://resolve?post=1", "tg://resolve/x?domain=example&post=1",
    "tg://privatepost?channel=x&post=1", "tg://privatepost?post=1", "tg://user?id=1",
    "tg://resolve?domain=example&post=1&post=2",
  ])
  func rejected(_ link: String) {
    #expect(TelegramMessageLink(link) == nil)
  }

  @Test func usernameRoutesAreUnchanged() {
    #expect(TelegramLink.destinations(inURL: "https://t.me/Example/123") == [.username("example")])
    #expect(TelegramLink.destinations(inURL: "https://t.me/c/100/1").isEmpty)
  }
}
