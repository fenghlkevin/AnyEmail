import Foundation

extension MailLibrary {
  static func examples(now: Date = Date()) -> MailLibrary {
    let office = MailAccount(name: "公司", email: "zhou@studio.example", demo: true)
    let home = MailAccount(name: "个人", email: "yizhou@example.com", demo: true, tone: 1)
    let news = MailAccount(name: "订阅", email: "read@example.net", demo: true, tone: 2)
    var library = MailLibrary(accounts: [office, home, news], primary: home.id)
    let names = [
      "xia": "林知夏", "zhou": "周明远", "ning": "陈若宁", "notion": "Notion",
      "figma": "Figma", "hill": "山野通讯", "book": "读书会",
    ]
    func add(
      _ owner: MailAccount, _ key: String, _ days: Int, _ hour: Int, _ minute: Int,
      _ subject: String, _ body: String, _ tag: MailTag, _ folder: MailFolder = .inbox,
      unread: Bool = false, starred: Bool = false, postcard: Bool = false
    ) {
      let calendar = Calendar.current
      let date = calendar.date(byAdding: .day, value: -days, to: now) ?? now
      let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
      library.messages.append(
        Mail(
          accountID: owner.id, folder: folder, contact: names[key] ?? key,
          address: key + "@example.com", subject: subject, body: body, date: time,
          unread: unread, starred: starred, tag: tag, attachment: postcard,
          avatar: key == "book" ? nil : key, postcard: postcard))
    }

    add(
      office, "xia", 0, 10, 24, "冬日明信片 · 京都初雪",
      "亦舟，早上好！\n\n京都系列的最后一张明信片画好了。这次把天空调暖了一点，想让雪天也有些温度。\n\n你觉得这版怎么样？如果没问题，周五就送去打样。\n\n知夏", .work,
      postcard: true)
    add(
      office, "zhou", 0, 9, 46, "本周产品设计评审",
      "下午三点在二楼竹影会议室见，带上最新的交互稿。\n\n这次主要看小屏幕上的操作。请每个人准备两个最常用的场景，我们一起走一遍。\n\n下午见！", .work,
      unread: true, starred: true)
    add(
      news, "notion", 0, 8, 32, "你的工作区每周摘要",
      "上周有 3 个页面更新，2 条新评论。\n\n林知夏更新了「冬季印刷计划」。\n\n周明远在「产品设计评审」中提到了你。", .work, unread: true)
    add(
      home, "ning", 1, 18, 5, "周末去安吉徒步吧",
      "找到一条穿过竹林的小路，发你看看。\n\n全程大约六公里，中间有一家小小的茶室。如果你也想去，我们周六早上八点从地铁站出发吧。\n\n若宁", .travel,
      unread: true, starred: true)
    add(
      office, "figma", 1, 16, 40, "邀请你查看「品牌手册」",
      "林知夏邀请你查看最新版本的品牌手册。\n\n她在封面和配色页留下了两条评论，等你确认。", .work, unread: true)
    add(
      news, "hill", 1, 11, 16, "第 42 期｜在冬天走进森林",
      "一封来自山里的信，关于冬青和白桦。\n\n冬天的林子格外安静。清早沿着溪水向上走，会遇见覆着薄霜的冬青，还有几棵高高的白桦。\n\n愿你也有一个清闲的午后。", .life)
    add(home, "book", 3, 15, 0, "十二月共读书目", "下次见面，聊聊《冬牧场》。请选一段喜欢的文字，周日下午带来和大家分享。", .life)
    add(office, "zhou", 3, 12, 0, "年度工作计划", "这里是我整理的初稿。", .work, .drafts)
    add(home, "ning", 3, 10, 0, "旅行照片", "上次旅行的照片已经整理好了，周末见面给你看！", .travel, .sent)
    add(home, "book", 4, 16, 0, "十一月读书会回顾", "感谢参加上周的分享会。下一次见面定在十二月。", .life, .archive)
    add(news, "hill", 4, 13, 0, "旧刊补寄", "上期通讯已补寄，祝阅读愉快。", .life, .trash)
    add(office, "xia", 4, 12, 0, "周五打样时间", "这周五印刷厂下午两点有空，我们一起去吧。", .work, .sent)
    add(office, "zhou", 5, 10, 0, "品牌规范已确认", "新的品牌规范已经归档，之后可以直接使用。", .work, .archive)
    add(office, "zhou", 5, 9, 0, "已取消的会议邀请", "明天上午的例会取消，大家可以继续手上的工作。", .work, .trash)
    add(home, "ning", 6, 18, 0, "周末出发时间", "早上八点见，我来带咖啡。", .travel, .drafts)
    add(home, "book", 6, 16, 0, "书单更新提醒", "本期书单已经发布。", .life, .trash)
    add(news, "hill", 6, 14, 0, "给编辑部的回信", "谢谢你们的冬日特刊，期待下一期。", .life, .sent)
    add(news, "hill", 6, 12, 0, "小径与山谷", "这一期，我们从南面的山谷出发。", .life, .archive)
    return library
  }

  mutating func deliverExamples(in accountID: UUID?) -> Int {
    let updates = [
      ("周明远", "zhou", "评审会议室调整", "下午改在三楼的松风会议室见。"),
      ("陈若宁", "ning", "周六的集合地点", "我们八点在地铁站 A 口见。记得带件外套！"),
      ("山野通讯", "hill", "冬日影像特刊", "本期来信整理了十张冬至时的照片。"),
    ]
    var count = 0
    for a in accounts where a.demo && (accountID == nil || a.id == accountID) {
      guard !messages.contains(where: { $0.accountID == a.id && $0.uid == "example" }) else {
        continue
      }
      let (name, key, title, body) = updates[a.tone % updates.count]
      messages.insert(
        Mail(
          accountID: a.id, contact: name, address: key + "@example.com",
          subject: title, body: body, uid: "example", unread: true, avatar: key), at: 0)
      count += 1
    }
    return count
  }
}
