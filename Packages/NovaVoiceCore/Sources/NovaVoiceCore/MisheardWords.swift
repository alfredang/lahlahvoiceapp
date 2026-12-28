import Foundation

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

/// Repairs words the recogniser nearly got right, before the language model sees the text.
///
/// Apple's recogniser can't be steered towards particular words: given the dictionary as
/// vocabulary it still writes "Bai Lebar" for "Paya Lebar". And its Mandarin model spells the
/// English words in mixed speech by ear ("meeding", "updit"). Both are close misses, so they're
/// matched by sound and spelling, against the user's dictionary and a list of English words that
/// are common in Chinese speech.
///
/// A wrong repair is worse than a misspelling, because it reads as if it were right. So a word
/// that is already a real English word is left alone unless the match is very close.
enum MisheardWords {
    /// - Parameters:
    ///   - isWord: whether the system's spelling checker accepts an English word.
    ///   - guesses: what the spelling checker suggests for a misspelled one.
    static func repair(
        _ text: String, terms: [String], locale: Locale, isWord: (String) -> Bool,
        guesses: (String) -> [String]
    ) -> String {
        let repaired = matchTerms(in: text, terms: terms, isWord: isWord)
        guard ["zh", "yue"].contains(locale.language.languageCode?.identifier ?? "") else { return repaired }
        return respellBorrowedWords(in: repaired, terms: terms, isWord: isWord, guesses: guesses)
    }

    /// The dictionary words that are in the text. Only these may be given to the language model:
    /// shown the whole list, it writes the others in as well.
    static func present(_ terms: [String], in text: String) -> [String] {
        terms.filter { count(of: $0, in: text) > 0 }
    }

    /// Whether an edit put in a dictionary word that wasn't said.
    static func addsTerm(_ output: String, to input: String, terms: [String]) -> Bool {
        terms.contains { count(of: $0, in: output) > count(of: $0, in: input) }
    }

    private static func count(of term: String, in text: String) -> Int {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return 0 }
        // Not \b: a Chinese character next to an English word isn't a word break.
        let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: term) + "(?![A-Za-z0-9])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    // MARK: - Dictionary

    private struct Token {
        let text: String
        let plain: String
        let range: Range<String.Index>
    }

    private struct Match {
        let range: Range<String.Index>
        /// Nil when the text is already right, and is only claimed.
        let term: String?
        let score: Double
    }

    static func matchTerms(in text: String, terms: [String], isWord: (String) -> Bool) -> String {
        let tokens = tokens(in: text)
        guard !tokens.isEmpty else { return text }
        let known = Set(terms.map(plain))
        var matches: [Match] = []

        for term in terms {
            let words = term.split { $0 == " " || $0 == "-" }.map { plain(String($0)) }
            let joined = plain(term)
            // Short terms sound like too many other words, and only Latin letters are compared.
            guard joined.count >= 5, (1...4).contains(words.count),
                term.allSatisfy({ $0.isASCII })
            else { continue }

            for length in max(1, words.count - 1)...(words.count + 2) {
                for start in tokens.indices where start + length <= tokens.count {
                    let window = tokens[start..<(start + length)]
                    let letters = window.reduce(0) { $0 + $1.plain.utf8.count }
                    guard abs(letters - joined.utf8.count) * 2 <= joined.utf8.count,
                        isRun(window, in: text), let first = window.first, let last = window.last
                    else { continue }
                    let whole = first.range.lowerBound..<last.range.upperBound
                    if window.map(\.plain).joined() == joined {
                        // "co-pilot studio" → "Copilot Studio". One that's already right is claimed
                        // too, so a wider match can't swallow the word beside it. Capitals are
                        // left to the pipeline's own dictionary step.
                        let isRight = text[whole].lowercased() == term.lowercased()
                        matches.append(Match(range: whole, term: isRight ? nil : term, score: 0))
                        continue
                    }
                    // Another dictionary word, spelled right, isn't a mishearing of this one.
                    if length == 1, known.contains(first.plain) { continue }
                    if let score = score(Array(window), against: words, isWord: isWord) {
                        matches.append(Match(range: whole, term: term, score: score))
                    }
                }
            }
        }

        // The closest match wins where two overlap, and a longer one between equals.
        var chosen: [Match] = []
        for match in matches.sorted(by: {
            $0.score != $1.score ? $0.score < $1.score : ($0.term?.count ?? .max) > ($1.term?.count ?? .max)
        }) where !chosen.contains(where: { $0.range.overlaps(match.range) }) {
            chosen.append(match)
        }
        var output = text
        for match in chosen.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            if let term = match.term { output.replaceSubrange(match.range, with: term) }
        }
        return output
    }

    /// How far what was heard is from a term, or nil when it's too far. The spelling checker is
    /// slow, so it's only asked about words that are already close.
    private static func score(_ heard: [Token], against term: [String], isWord: (String) -> Bool) -> Double? {
        // Some words right, the others not real words: "Tertiary impotech", "legentic AI".
        if heard.count == term.count, heard.count > 1 {
            let wrong = zip(heard, term).filter { $0.plain != $1 }
            if wrong.count < heard.count {
                let distances = wrong.map { distance($0.0.plain, $0.1, limit: 0.42) }
                // Real words have to be very close: "cloud code", but not "clear code".
                if zip(wrong, distances).allSatisfy({ $1 <= 0.2 || ($1 <= 0.42 && !isWord($0.0.text)) }) {
                    return (distances.max() ?? 0) * 0.5
                }
                // "Claude mode" is real words, so it's what was said. "Bai Lebar" isn't, and can
                // still be "Paya Lebar" below.
                if heard.allSatisfy({ isWord($0.text) }) { return nil }
            }
        }
        let joined = term.joined()
        let whole = distance(heard.map(\.plain).joined(), joined, limit: 0.25)
        guard whole <= 0.25 else { return nil }
        guard heard.allSatisfy({ isWord($0.text) }) else { return whole }
        // One real word is what was said. Several can be a long term split up, as in
        // "skilled future" for "SkillsFuture".
        return heard.count > 1 && whole <= 0.18 && joined.count >= 10 ? whole : nil
    }

    // MARK: - English words in Chinese speech

    static func respellBorrowedWords(
        in text: String, terms: [String], isWord: (String) -> Bool, guesses: (String) -> [String]
    ) -> String {
        let known = Set(terms.flatMap { $0.split(separator: " ").map { plain(String($0)) } })
        var output = text
        for token in tokens(in: text).reversed() {
            let word = token.plain
            // Capitals inside a word, or no vowels, are a brand or an abbreviation.
            guard word.count >= 4, word.allSatisfy(\.isLetter), !known.contains(word),
                token.text.dropFirst().allSatisfy(\.isLowercase),
                word.contains(where: { "aeiou".contains($0) }),
                !isWord(token.text), !isWord(word)
            else { continue }
            let ranked = borrowedWords
                // "openai" and "notebooklm" are names built on a word, not that word misspelled.
                .filter { abs($0.count - word.count) <= 3 && !word.contains($0) && differsByDroppedSounds(word, $0) }
                .map { (word: $0, distance: distance(word, $0)) }
                .sorted { $0.distance < $1.distance }
            guard let best = ranked.first, best.distance <= 0.3 else { continue }
            // Close in sound only isn't enough: "tpqa" isn't "topic".
            let longest = max(best.word.count, word.count)
            guard edits(Array(word.utf8), Array(best.word.utf8)) * 20 <= longest * 7 else { continue }
            // Two equally good guesses mean neither is known to be right.
            if ranked.count > 1, ranked[1].distance - best.distance < 0.04 { continue }
            // Nor when the spelling checker knows a closer word: "pring" is nearer "bring" or
            // "print" than "parking".
            let closer = guesses(word).contains { $0.allSatisfy(\.isLetter) && distance(word, $0.lowercased()) < best.distance }
            guard !closer else { continue }
            output.replaceSubrange(token.range, with: best.word)
        }
        return output
    }

    /// Whether the consonants are the same but for some missing or added, as in "appove" for
    /// "approve". One swapped for another ("cordation", "condition") points to a different word.
    static func differsByDroppedSounds(_ a: String, _ b: String) -> Bool {
        let x = sound(a), y = sound(b)
        let short = x.count < y.count ? x : y
        let long = x.count < y.count ? y : x
        var rest = Substring(long)
        for character in short {
            guard let index = rest.firstIndex(of: character) else { return false }
            rest = rest[rest.index(after: index)...]
        }
        return true
    }

    /// English words people in Singapore and Malaysia commonly use in the middle of Mandarin.
    static let borrowedWords: [String] = """
        account admin agenda agent airport analysis app appointment approve apply arrange assessment \
        assignment assistant attachment attend attendance audit backup balance bank battery benefit \
        birthday bonus book boss branch brand break brief browser budget bug business button calendar \
        call camera campaign cancel canteen career case cash certificate change charge chart chat check \
        claim class clean clear click client clinic close cloud coach code coffee colleague comment \
        commission company compare complain computer condition conference confirm connect contact content \
        contract control copy corporate cost counter course cover credit culture customer data database \
        date deadline deal debug decide default delay delete deliver delivery demo department deploy \
        deposit design desktop detail develop developer device director discount discuss display document \
        double download draft drive due edit effort email engineer enquiry error event excel exchange \
        exam experience expire export extend extra facilitator factor fail feature feedback figure file \
        fill final finance finish fix flexible flight flow focus folder follow form format free friday \
        full function funding goal grant graph group growth guarantee guide handle holiday hotel image \
        import improve income info install insurance intern internet interview invite invoice issue item \
        join keyboard label laptop launch layout lead leader learner leave lecture lesson level library \
        license limit link list location login logo lunch machine maintain manage management manager \
        manual market marketing material meeting member memo menu message method microphone mobile model \
        module monday money monitor music network notebook notice number offer office online open \
        option order organise original outlet package page paper parking participant partner password \
        payment performance permission phone photo plan platform policy portal position poster power \
        practice prepare present presentation price print printer privacy problem process product \
        profile program programme progress project promote promotion proposal public purchase quality \
        quarter question queue quotation quote ready receipt receive recommend record recording refund \
        register registration reject remind reminder renew rental repair reply report request reschedule \
        research reset resign resource restart restaurant result resume review revise risk salary \
        sales sample saturday save scan schedule school scope screen screenshot script search section \
        security select send senior server service session setting setup share shopping sign simple \
        slides software solution special speaker sponsor staff standard start status step storage store \
        strategy student submit subsidy summary sunday supplier support survey system table target task \
        tax teacher team template terms test thursday ticket time title topic total track trainer \
        training transfer travel trial tuesday tutorial update upgrade upload urgent user vendor venue \
        version video virtual visa volunteer voucher website wednesday weekend welcome window workflow \
        workshop
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    // MARK: - Distance

    /// 0 for the same word, towards 1 for unrelated ones. Half is spelling, half is sound.
    /// Both are lower case letters and digits. Past `limit`, the answer is only known to be over it.
    static func distance(_ a: String, _ b: String, limit: Double = 1) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 1 }
        let x = Array(a.utf8), y = Array(b.utf8)
        let spelling = Double(edits(x, y)) / Double(max(x.count, y.count))
        guard spelling / 2 <= limit else { return 1 }
        let p = Array(sound(a).utf8), q = Array(sound(b).utf8)
        return (spelling + Double(edits(p, q)) / Double(max(p.count, q.count, 1))) / 2
    }

    /// The consonants a word is built on, with the ones recognisers mix up made the same.
    static func sound(_ word: String) -> String {
        var text = word
        for (from, to) in [
            ("tion", "xn"), ("sion", "xn"), ("sch", "sk"), ("tch", "x"), ("dg", "j"), ("ph", "f"), ("gh", ""),
            ("ck", "k"), ("sh", "x"), ("ch", "x"), ("th", "t"), ("qu", "k"), ("ce", "se"), ("ci", "si"),
            ("cy", "sy"), ("ge", "je"), ("gi", "ji"), ("x", "ks"),
        ] where !(from == "x" && word.contains(where: { "sc".contains($0) })) {
            text = text.replacingOccurrences(of: from, with: to)
        }
        let same: [Character: Character] = [
            "c": "k", "q": "k", "g": "k", "d": "t", "b": "p", "v": "f", "z": "s",
        ]
        var result = ""
        for (index, character) in text.enumerated() {
            if "aeiou".contains(character) {
                if index == 0 { result = "a" }
                continue
            }
            if "hwy".contains(character), index > 0 { continue }
            let letter = same[character] ?? character
            if result.last != letter { result.append(letter) }
        }
        return result
    }

    private static func edits(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard !a.isEmpty else { return b.count }
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let next = min(row[j + 1] + 1, row[j] + 1, diagonal + (x == y ? 0 : 1))
                diagonal = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }

    // MARK: - Words

    /// Lower case letters and digits only.
    private static func plain(_ word: String) -> String {
        word.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Latin words. A possessive "'s" isn't one, so "Supabase's" keeps its ending, and nor are the
    /// parts of a web or email address.
    private static func tokens(in text: String) -> [Token] {
        guard let regex = try? NSRegularExpression(pattern: "[A-Za-z0-9]+") else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            if range.lowerBound > text.startIndex,
                "'’.@/_".contains(text[text.index(before: range.lowerBound)])
            { return nil }
            if range.upperBound < text.endIndex, "@/_.".contains(text[range.upperBound]) {
                // A full stop at the end of a sentence is fine. One inside "example.com" isn't.
                let next = text.index(after: range.upperBound)
                if text[range.upperBound] != "." { return nil }
                if next < text.endIndex, text[next].isASCII, text[next].isLetter || text[next].isNumber { return nil }
            }
            let word = String(text[range])
            return Token(text: word, plain: word.lowercased(), range: range)
        }
    }

    /// Whether only a space or a hyphen separates each word from the next.
    private static func isRun(_ window: ArraySlice<Token>, in text: String) -> Bool {
        zip(window, window.dropFirst()).allSatisfy { a, b in
            let between = text[a.range.upperBound..<b.range.lowerBound]
            return between == " " || between == "-"
        }
    }
}

/// The system's English spelling checker, on this device.
@MainActor
enum EnglishSpelling {
    private static var answers: [String: Bool] = [:]

    static func isWord(_ word: String) -> Bool {
        if let answer = answers[word] { return answer }
        if answers.count > 2000 { answers = [:] }
        let answer = check(word)
        answers[word] = answer
        return answer
    }

    private static func check(_ word: String) -> Bool {
        // British spellings too: "licence" and "programme" are right.
        ["en_US", "en_GB"].contains { language in
            #if canImport(AppKit)
                let misspelled = NSSpellChecker.shared.checkSpelling(
                    of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0,
                    wordCount: nil)
                return misspelled.location == NSNotFound || misspelled.length == 0
            #elseif canImport(UIKit)
                return UITextChecker().rangeOfMisspelledWord(
                    in: word, range: NSRange(word.startIndex..., in: word), startingAt: 0, wrap: false,
                    language: language
                ).location == NSNotFound
            #else
                return true
            #endif
        }
    }

    static func guesses(_ word: String) -> [String] {
        let range = NSRange(word.startIndex..., in: word)
        #if canImport(AppKit)
            return NSSpellChecker.shared.guesses(
                forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: 0) ?? []
        #elseif canImport(UIKit)
            return UITextChecker().guesses(forWordRange: range, in: word, language: "en") ?? []
        #else
            return []
        #endif
    }
}
