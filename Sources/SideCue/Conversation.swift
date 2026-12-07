import Foundation

enum Speaker: String, Codable, CaseIterable { case me, other }
enum CaptureMode: String, Codable, CaseIterable { case call, room }
enum CueState: String, Codable { case generating, ready, failed, interrupted }

struct SpeechEvent {
    let speaker: Speaker
    let text: String
    let isFinal: Bool
    let id: UUID
    var date = Date()
}

struct SpokenTurn: Codable, Identifiable {
    var id = UUID()
    var speaker: Speaker
    var text: String
    var date = Date()
}

struct Cue: Codable, Identifiable {
    var id = UUID()
    let questionID: UUID
    var text = ""
    var state: CueState = .generating
    var date = Date()
}

struct Conversation: Codable, Identifiable {
    var id = UUID()
    var title = "新对话"
    var createdAt = Date()
    var turns: [SpokenTurn] = []
    var cues: [Cue] = []
    var isExample = false
    var preparation: SessionPreparation?
    var importedRecord: ImportedRecordInfo?
    var hasContent: Bool { !turns.isEmpty || preparation?.isEmpty == false }

    mutating func record(_ turn: SpokenTurn) {
        if let index = turns.firstIndex(where: { $0.id == turn.id }) {
            turns[index] = turn
        } else {
            let next = turns.firstIndex(where: { $0.date > turn.date }) ?? turns.endIndex
            turns.insert(turn, at: next)
        }
        refreshTitle()
    }

    mutating func refreshTitle() {
        guard !isExample else { return }
        if let topic = preparation?.topic, !topic.isEmpty { title = topic }
        else if let opening = turns.first?.text {
            title = String(opening.prefix(24)) + (opening.count > 24 ? "…" : "")
        } else { title = preparation.flatMap { $0.isEmpty ? nil : $0.displayTitle } ?? "新对话" }
    }

    // The spoken history is kept separate from meeting notes and generated suggestions.
    func history(through id: UUID, pending: [SpokenTurn] = []) -> [SpokenTurn] {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return [] }
        let end = turns[(index + 1)...].firstIndex { $0.speaker == .other } ?? turns.endIndex
        let cutoff = end == turns.endIndex ? Date.distantFuture : turns[end].date
        let spoken = Array(turns.prefix(end))
        let audible = pending.filter { draft in
            draft.speaker == .me && draft.date < cutoff && !spoken.contains(where: { $0.id == draft.id })
        }
        return (spoken + audible).sorted { $0.date < $1.date }
    }
}

struct ConversationExample: Decodable, Identifiable {
    let id: String
    let title: String
    let exchanges: [Exchange]

    struct Exchange: Decodable {
        let question: String
        let suggestion: String
        var spokenReply: String? = nil
    }

    static let bundled = [kafka, paymentEvents]

    static let kafka = ConversationExample(id: "kafka", title: "Kafka 高可用", exchanges: [
        Exchange(
            question: "Kafka 的高可用是如何实现的？",
            suggestion: """
            拿订单事件举例。掉一个可用区以后，我希望已经回复成功的订单还能读到，新订单也能在切换后继续写。为此我把每个分区的三个副本分到三个区，写入都经过分区的 leader。跟得上它的副本组成 ISR。生产者用 acks=all，等当前 ISR 都收到记录才算写成功。再把 min.insync.replicas 设为 2，避免只剩一个副本时还向订单系统报成功。

            如果 leader 所在的区掉了，控制器优先选仍在 ISR 的健康副本接手，客户端刷新元数据后重试。三个 KRaft controller 也分散到三个区，这样失去一个区后，剩余多数还能完成选主。只要另外两个数据副本仍同步，就能恢复强确认写入。
            """,
            spokenReply: "我们给订单主题配了跨区三副本，acks=all，最小 ISR 设为二。我最关心的是，订单系统只要收到了成功，切换后就还能读到这条事件。"
        ),
        Exchange(
            question: "你刚才把最小 ISR 设为二。假设三个副本都在 ISR 里，第三个变慢了，前两个写完就能返回成功吗？",
            suggestion: """
            要等第三个。二是允许写入所需的最小同步副本数。只要第三个仍在 ISR，acks=all 就还要等它。等它追上，或者它被移出 ISR 且剩余两个都收到了记录，这次写入才有机会拿到成功确认。如果又掉一个，只剩 leader，新的强确认写入就会失败。调低门槛可以继续接单，代价是唯一副本再故障时，已经确认的订单也有丢失风险。

            我还会把生产者超时单独记下来。可能消息已经提交，只是成功响应没回来。客户端超时这一条证据，无法判定记录是否丢失。
            """,
            spokenReply: "两个是下限，三个都在 ISR 时要等三个。我会把明确成功和超时分开记，同一个订单事件即使超时也可能已经写进去了。"
        ),
        Exchange(
            question: "按你刚才说的成功、超时两份清单，怎么演练一次故障，验出有没有丢消息或重复？",
            suggestion: """
            我会在测试集群持续写带唯一业务 ID 的事件，每次请求都记下结果。在三个副本都同步时隔离 leader 所在的区，计时直到第一次恢复成功写入。新 leader 应包含此前已提交的数据。若集群启用了 ELR，ISR 没有可用候选时，还可能由控制器记录的安全候选接任。强行提升普通落后副本会让这项保证失效。

            再让第二个副本退出 ISR，确认跌破门槛后新请求拿不到成功。恢复副本后，从演练前的位点把这批记录读完，逐个查成功清单里的 ID。超时 ID 出现一次，说明消息已经写入。同一个业务 ID 出现两次，就查应用是否重新发送了同一订单。最后分别报告已确认消息的缺口、重复数和恢复写入耗时。
            """
        )
    ])

    static let paymentEvents = ConversationExample(id: "paymentEvents", title: "支付事件平台设计", exchanges: [
        Exchange(
            question: "支付事件平台的设计思路是什么？",
            suggestion: """
            假设一笔 100 元的支付已经成功，支付服务刚更新完订单就重启了。账务怎么知道要记这笔钱？我会在一个本地事务里把支付单从处理中改成成功，同时插入一条待发送事件，记下事件 ID、支付单号、金额和币种。事务回滚，两项一起撤销。渠道重发回调时，已经成功的订单也不会再触发这次状态变化。

            独立的投递器把已提交的事件发到 Kafka，收到确认后才标记已发送。账务和通知分别消费，通知堆积也不用让用户等支付结果。这样可以接受下游晚一点收到，但每笔尚未送出的事件都查得到。我会监控最老一条待发送事件等了多久，发现积压就能定位到具体支付单。
            """,
            spokenReply: "我们把支付状态和发件箱写在同一个事务。拿这笔 100 元收款来说，事件 ID 在落库时就定好了，投递器只有收到 Kafka 确认才标成已发送。"
        ),
        Exchange(
            question: "你说收到 Kafka 确认才标记。如果确认刚回来进程就退出，这 100 元再发一遍，账务怎么办？",
            suggestion: """
            重启后，发件箱里这条记录还待发送，所以会用原事件 ID 再投一次。账务消费者把消费登记和借贷分录写进同一个数据库事务，事件 ID 有唯一约束。事务提交后才提交 Kafka 位点。即使记账成功后立刻重启，重放也只会找到原来的登记。若上次事务回滚，这次还能完整入账。

            还有一种重复发生在更上游。渠道可能用另一个通知 ID 再报告同一次收款，所以我会给收款入账也加业务唯一键，用渠道、商户和对应的收款流水号来识别。发现同一业务键金额或币种不一致，要挂起核查。处理部分退款时换用各自的退款流水号，一笔付款可以合法地退多次。
            """,
            spokenReply: "我会保留两种标识。事件 ID 用来识别平台重投，渠道流水号用来识别同一次资金动作。部分退款各有退款号，都挂在原收款下面。"
        ),
        Exchange(
            question: "沿用你的退款号设计，这 100 元先后退 20 元和 30 元，两条通知乱序，其中一条又重发。你怎么验账？",
            suggestion: """
            我预期能查到一笔 100 元收款和两笔独立退款，净收 50 元。30 元的通知先到，就用它自己的退款号记账。同一个号再到一次，只核对已有记录。20 元那笔有不同的退款号，仍然要记。如果原收款还没入账，我会先保存这笔待处理退款，等收款补齐后再处理，避免乱序时直接丢掉通知。

            验收时我会打乱三条通知、重复投递，并让消费者在账务事务提交后、提交位点前重启一次。等重放结束，用渠道明细逐笔核对流水号、币种、金额和借贷分录。这一步不能只比总额，两处方向相反的差错可能恰好抵消。
            """
        )
    ])
}

enum QuestionDetector {
    private static let questionMarks = CharacterSet(charactersIn: "?？¿؟՞;⁇⁈⁉﹖")
    // Common unpunctuated ASR forms with a distinct interrogative construction.
    private static let otherLanguages = #"(?i)(ですか|ますか|でしょうか|습니까|입니까|십니까|합니까|됩니까)[。.!！…\s]*$|^(?:هل\s|est-ce\s+qu[e’']|qu[’']est-ce\s+qu|por\s+qué\s|wie\s+würden\s+sie\b|können\s+sie\b)"#
    private static let english = #"(?i)(^|[.!]\s+)(what|why|how|who|when|where|which|whose|can you|could you|would you|do you|did you|have you|are you|is there|tell (me|us)|walk (me|us) through|explain|describe)\b"#
    private static let chinese = #"^(?:好[的啊]?|嗯|你好|您好)?\s*(?:我想|想|我)?(?:请问|請問|请教|請教)|(吗|嗎|么|麼|呢)[。！!…\s]*$|能不能|能否|可否|是否|是不是|有没有|有沒有|要不要|怎么样|怎麼樣|为什么|為什麼|怎么|怎麼|如何|多少|哪[些个個里裡儿兒种種位天项項一周组組年条條家]|星期几|星期幾|周几|週幾|几点|幾點|几[号號天周位个個人次种種]|什么时候|什麼時候|什么|什麼|谁|誰|(请|請|麻烦|麻煩|能|可以|你|您|我想听你|我想聽你).{0,6}(介绍|介紹|讲讲|講講|说说|說說|谈谈|談談|解释|解釋|举例|舉例|重复|重複|分享)|^(介绍一下|介紹一下|说说|谈谈|讲讲|举个例子|聊聊|描述一下)"#
    static func matches(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > 1 else { return false }
        if text.rangeOfCharacter(from: questionMarks) != nil { return true }
        if text.range(of: otherLanguages, options: .regularExpression) != nil { return true }
        let clauses = text.components(separatedBy: CharacterSet(charactersIn: "。！!；;，,\n"))
        return clauses.contains { clause in
            let clean = clause.trimmingCharacters(in: .whitespaces)
            let indirect = ["没什么", "沒什麼", "什么都", "什麼都", "没怎么", "无论如何", "不管怎么", "我知道怎么", "我知道如何", "我不知道", "我们讨论了", "我们介绍了", "我介绍一下"]
            return clean.range(of: english, options: .regularExpression) != nil ||
                (!indirect.contains(where: clean.contains) && clean.range(of: chinese, options: .regularExpression) != nil)
        }
    }
}

extension Conversation {
    /// Join suggestions to the question they answer, without adding them to the spoken transcript.
    func readableRecord() -> String {
        let suggestions = Dictionary(grouping: cues, by: \.questionID)
        let locale = Locale(identifier: "zh_CN")
        var sections = [title, createdAt.formatted(.dateTime.year().month().day().hour().minute().locale(locale))]
        for turn in turns {
            let time = turn.date.formatted(.dateTime.hour().minute().second().locale(locale))
            let speaker = turn.speaker == .me ? "我的原话" : "对方原话"
            sections.append("【\(speaker) · \(time)】\n" + turn.text)
            for suggestion in suggestions[turn.id] ?? [] {
                switch suggestion.state {
                case .ready:
                    sections.append("【AI 建议回答】\n" + suggestion.text)
                case .interrupted, .generating:
                    if !suggestion.text.isEmpty { sections.append("【AI 建议回答 · 未完成】\n" + suggestion.text) }
                case .failed:
                    break // A provider's diagnostic is not an answer.
                }
            }
        }
        return sections.joined(separator: "\n\n")
    }
}
