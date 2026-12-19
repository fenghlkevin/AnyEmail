import Foundation

let title = String(repeating: "中文主题🙂", count: 9)
let raw = try envelope(
  from: "me@example.org", to: "you@example.org", subject: title, body: "你好\r\n.\n世界")
let message = Message.parse(raw)
precondition(message.subject == title)
precondition(message.body == "你好\r\n.\r\n世界")
precondition(message.timestamp != nil && message.address == "me@example.org")
precondition(!raw.contains("\r\n.\r\n"))
precondition(Message.parse(raw).uid == message.uid)
precondition(Message.parse(raw + "x").uid != message.uid)
precondition(!validAddress("x@example.com\r\nBcc: y@example.com"))
precondition(!validAddress("x@example.com\n"))
precondition(!validAddress("foo..bar@example.org"))
precondition(!validAddress("foo@example..org"))
precondition(validAddress("foo+tag@host.example.org"))
precondition(
  (try? envelope(
    from: "me@example.org", to: "you@example.org", subject: "a\r\nBcc: b@example.org", body: "test"))
    == nil)
precondition(Message.decode("=?UTF-8?Q?hello_world?=") == "hello world")
precondition(Message.decode("=?ISO-8859-1?Q?caf=E9?=") == "café")
let sample = [
  "Content-Type: multipart/alternative; boundary=\"part\"", "", "--part",
  "Content-Type: text/plain", "Content-Transfer-Encoding: quoted-printable", "", "=E4=BD=A0=",
  "=E5=A5=BD", "--part--",
].joined(separator: "\r\n")
precondition(Message.parse(sample).body == "你好\r\n")
precondition(!Message.parse(sample).hasAttachment)
precondition(Message.parse("Content-Type: text/html\r\n\r\n<script>").body.contains("纯文本"))
let withAttachment = [
  "From: =?UTF-8?B?5L2g5aW9?= <hello@example.org>",
  "Reply-To: 别名 <reply@example.org>",
  "Date: Fri, 1 Jan 2021 08:00:00 +0800 (CST)",
  "Subject: =?UTF-8?B?5L2g?=", "\t=?UTF-8?B?5aW9?=",
  "Content-Type: multipart/mixed;", " boundary = \"outer part\"", "", "preamble", "--outer part",
  sample, "--outer part", "Content-Type: application/pdf; name=\"a.pdf\"",
  "Content-Disposition: attachment; filename=\"a.pdf\"", "", "garbage", "--outer part--",
  "epilogue",
].joined(separator: "\r\n")
let mixed = Message.parse(Data(withAttachment.utf8), uid: "stable-id")
precondition(mixed.uid == "stable-id" && mixed.hasAttachment)
precondition(mixed.body == "你好\r\n" && mixed.subject == "你好")
precondition(mixed.sender == "你好 <hello@example.org>" && mixed.address == "reply@example.org")
precondition(mixed.timestamp == Date(timeIntervalSince1970: 1_609_459_200))
let gbk =
  "Content-Type: text/plain; charset=gb18030\r\nContent-Transfer-Encoding: base64\r\n\r\nxOO6ww=="
precondition(Message.parse(gbk).body == "你好")
let html = """
  <!DOCTYPE html><HTML><head><title>hidden</title></head><body>
  <script>bad()</script><STYLE>p{display:none}</STYLE><!--hidden-->
  <p>你好&nbsp;<b>世界</b>&amp;朋友<br>今天 &#x1F642; &#65;</p>
  <img src="https://example.org/tracker"><a href="https://example.org">链接</a>
  <iframe src="https://example.org">hidden</iframe></body></HTML>
  """
let htmlPart =
  "Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
  + Data(html.utf8).base64EncodedString()
precondition(Message.parse(htmlPart).body == "你好 世界&朋友\n今天 🙂 A\n链接")
let alternate = [
  "Content-Type: multipart/alternative; boundary=alt", "", "--alt", htmlPart,
  "--alt", "Content-Type: text/plain", "", "以纯文本为准", "--alt--",
].joined(separator: "\r\n")
precondition(Message.parse(alternate).body == "以纯文本为准\r\n")
precondition(
  Message.parse("Content-Disposition: attachment; filename=example.html\r\n" + htmlPart).body
    .contains("纯文本"))
precondition(Message.parse(alternate).html == html)
let plainFirst = ["Content-Type: multipart/alternative; boundary=test", "", "--test",
  "Content-Type: text/plain", "", "preview", "--test", htmlPart, "--test--"].joined(separator: "\r\n")
precondition(Message.parse(plainFirst).html == html)
precondition(Message.parse(plainFirst).body == "preview\r\n")
precondition(Message.parse("Content-Disposition: attachment; filename=example.html\r\n" + htmlPart).html == nil)
let threaded = try envelope(from: "a@example.org", to: "b@example.org", subject: "Re: test",
  body: "Reply", replyParent: "<original@example.org>")
precondition(threaded.contains("In-Reply-To: <original@example.org>\r\nReferences: <original@example.org>"))
precondition(Message.parse(threaded).replyParent == "<original@example.org>")
let unsafeParent = try envelope(from: "a@example.org", to: "b@example.org", subject: "test",
  body: "Reply", replyParent: "<original@example.org>\r\nBcc: wrong@example.org")
precondition(!unsafeParent.contains("Bcc:") && !unsafeParent.contains("In-Reply-To:"))
print("Message and reply threading checks passed")
