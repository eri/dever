import CryptoKit
import Foundation
import os

// A long Slack message shown as its summary in the rail (docs/on-device-ai.md, 5.7). The rail
// already cuts a long message at four lines; the summary takes the place of that cut, the
// original stays one click away, and the room always shows the messages themselves.

enum MessageSummary {
    /// Why a summary was or was not written: counts and reasons only, never a message's words.
    static let log = Logger(subsystem: "io.github.eri.dever", category: "intelligence")

    /// Same test as the rail's "Show more": only a message the rail would cut is shown as its summary.
    static let minimumLength = 200
    /// Longest summary worth showing, as a share of the original: past it, the original reads as fast.
    static let longestShare = 0.7
    /// And in characters: a summary is two lines of the rail, and most of one line of the
    /// Overview, whatever the message.
    static let longest = 120

    /// Raised when the instructions or the limits change: summaries kept from before are
    /// another version, and are written again.
    static let revision = 3

    struct Input: Equatable, Sendable {
        let author: String
        let text: String
        /// English name of the language to write in ("French").
        let language: String
        /// An edited message is another input. The same from one launch to the next (a summary
        /// kept on disk is found again), which `hashValue` is not.
        var version: String {
            let digest = SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            return "\(revision)-\(language)-\(text.count)-\(digest)"
        }
    }

    static func isLong(_ message: SlackMessage) -> Bool {
        (message.text?.count ?? 0) > minimumLength && !message.isSystem
    }

    /// The message asks something of the reader: a request or a question, in a message that
    /// names them, with an @ or by a word of their name. Read from the message, not asked of the
    /// model, which takes the author of a request for its target.
    static func isForReader(_ message: SlackMessage, kind: String?, me: String?, users: [String: SlackUser]) -> Bool {
        guard let kind, kind == "Request" || kind == "Question", let me else { return false }
        if (message.text ?? "").contains("<@\(me)") { return true }
        return names(SlackPlain.text(message.text ?? "", users: users), reader: users[me]?.name ?? "")
    }

    /// `text` holds a word of the reader's name ("Sam" for "Sam Rivers"), as a whole word, whatever
    /// the case and the accents. Words of one or two letters do not count.
    static func names(_ text: String, reader: String) -> Bool {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 })
        }
        return !words(text).isDisjoint(with: words(reader))
    }

    /// The message as plain words on one line: what the model reads. Slack's marks for bold and code are noise to the
    /// model, and it copies them out.
    static func plain(_ message: SlackMessage, users: [String: SlackUser]) -> String {
        SlackPlain.text(message.text ?? "", users: users)
            .replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
    }

    /// A summary will be asked for this message: long, and still long once its marks are gone.
    /// The rail holds the summary's place from the start for these, and only for these.
    static func isSummarised(_ message: SlackMessage, users: [String: SlackUser]) -> Bool {
        isLong(message) && plain(message, users: users).count > minimumLength
    }

    static func subject(channel: String, ts: String) -> IntelligenceStore.Subject {
        .init(feature: .messageSummary, id: "\(channel)/\(ts)")
    }

    /// The input for a message, or nil when it is not one the rail cuts.
    static func input(_ message: SlackMessage, users: [String: SlackUser], languageCode: (String) -> String) -> Input? {
        guard isLong(message) else { return nil }
        // Names not known yet: the text would change once they are, and with it the version,
        // and what the model was writing would be thrown away.
        if users.isEmpty, (message.text ?? "").contains("<@") { return nil }
        let text = plain(message, users: users)
        guard text.count > minimumLength else { return nil }
        let language = Locale(identifier: "en_US").localizedString(forLanguageCode: languageCode(text)) ?? "English"
        return Input(author: message.user.flatMap { users[$0]?.name } ?? "Someone", text: text, language: language)
    }

    /// The kinds a message can be, as shown at the head of its summary.
    static let kinds = ["Request", "Question", "Problem", "Update"]
    /// The kinds that call for someone: shown in ink, the others muted.
    static let pressing: Set<String> = ["Request", "Question", "Problem"]

    /// `local`: worded for Gemma (see `AnswerShape.messageSummary`), which took polite asks for
    /// news; Apple's model keeps the wording it already gets right.
    static func instructions(_ input: Input, local: Bool = false) -> String {
        let base = """
        You shorten one message from a team chat for someone who has not read the channel.
        Give its point in one short full sentence of at most 14 words, in \(input.language) whatever language the message is in, then say what kind of message it is. The sentence must stand on its own: name who or what it is about (the feature, the ticket, the person), then what is asked, wrong, decided or announced. Use as few words as the point needs.
        Do not list what the message lists: give the outcome. Keep names, numbers and ticket identifiers exactly as written. Use only what the message says, and do not make a statement stronger than the message does. No greeting, no opinion, no "this message", no formatting marks.
        The kind says what the message expects of its readers. Request: someone is asked to do, send, check, fix or decide something. Question: an answer or an opinion is asked for. Problem: a bug, a failure, a delay or a risk is reported, without asking anyone in particular. Update: the rest, such as progress, news, a decision, a welcome. A reported bug, failure, delay or risk is a Problem, never an Update.
        The sentence says what the message says, in its own terms: name the bug, the delay or the request itself, never a general phrase about it.
        """
        guard local else { return base }
        return base
            .replacingOccurrences(of: "Request: someone is asked to do, send, check, fix or decide something.",
                                  with: "Request: someone is asked to do, send, check, fix, look at or decide something, however politely or indirectly: a wish addressed to someone and a task assigned to someone are Requests.")
            .replacingOccurrences(of: "A reported bug, failure, delay or risk is a Problem, never an Update.",
                                  with: "A reported bug, failure, delay or risk is a Problem, never an Update. A message that asks anything of anyone is never an Update.")
            + "\nWhen the message asks something of someone, the sentence says who asks whom to do what, starting with the author's name, and names the feature or ticket the ask is about."
    }

    /// The model's answer as shown, or nil when it is not worth the place of the original:
    /// empty, too long for two lines, or nearly as long as the message.
    static func text(from answer: MessageSummaryAnswer, original: String) -> GeneratedText? {
        var plain = answer.summary.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "Request: get the screenshots": the kind has its own place at the head of the block.
        for kind in kinds where plain.lowercased().hasPrefix(kind.lowercased() + ":") {
            plain = String(plain.dropFirst(kind.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        // Whole sentences only, as many as fit: a summary cut mid-sentence reads as a broken one.
        var summary = ""
        plain.enumerateSubstrings(in: plain.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            if summary.count + sentence.count > longest + 1 { stop = true } else { summary += sentence }
        }
        summary = summary.trimmingCharacters(in: .whitespaces)
        guard summary.count > 2, Double(summary.count) <= Double(original.count) * longestShare else { return nil }
        summary = summary.prefix(1).uppercased() + summary.dropFirst()
        return GeneratedText(sentences: [.init(text: summary)],
                             kind: kinds.first { $0.lowercased() == answer.kind.lowercased() })
    }

    /// Asks the model, behind anything on screen that waits for it: Local Intelligence once
    /// installed, Apple's model otherwise. A message longer than the context is read from its
    /// start, as far as fits.
    static func write(_ input: Input, with intelligence: Intelligence = .shared) async throws -> GeneratedText {
        if IntelligenceStatus.snapshotOverride != nil { return sample }
        return try await intelligence.perform(.background, for: .messageSummary) { model in
            let instructions = instructions(input, local: model.isLocal)
            let room = TextBudget.room(contextSize: model.contextSize, instructions: await model.tokenCount(instructions), reserve: 200)
            var prompt = "\(input.author): \(input.text)"
            let tokens = await model.tokenCount(prompt)
            if tokens > room, tokens > 0 {
                prompt = String(prompt.prefix(prompt.count * room / tokens * 9 / 10))
            }
            do {
                let answer = try await model.summarise(instructions: instructions, prompt: prompt)
                guard let text = text(from: answer, original: input.text) else {
                    log.notice("message summary: silent, nothing shorter than the \(input.text.count) characters of the message")
                    throw IntelligenceError.silent
                }
                log.notice("message summary: written, \(input.text.count) characters to \(text.sentences.first?.text.count ?? 0)")
                return text
            } catch {
                log.error("message summary: silent, the model failed: \(String(String(describing: error).prefix(160)), privacy: .public)")
                throw error
            }
        }
    }

    static let sampleRequest = GeneratedText(sentences: [
        .init(text: "Kyryl asks Sam to fix SUP-931 before the release.")
    ], kind: "Request")

    /// A made-up summary for captures (`DEVER_SNAPSHOT_INTELLIGENCE`).
    static let sample = GeneratedText(sentences: [
        .init(text: "The final QA report of AI Tips passes 21 of 24 criteria; SUP-931 is to fix before the release.")
    ], kind: "Problem")
}
