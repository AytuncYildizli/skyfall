import Foundation

// ---------------------------------------------------------------------------
// TextNorm — normalisation shared by WER, exact match and intent match
// ---------------------------------------------------------------------------

/// Single-word number words, as `say` reads them and ASR may write them back.
let NUMBER_WORDS: [String: String] = [
    "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
    "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
    "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14",
    "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18",
    "nineteen": "19", "twenty": "20", "thirty": "30", "forty": "40",
    "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80",
    "ninety": "90", "oh": "0",
]

/// Normalise a transcript or command for comparison:
/// - lowercase; every non-alphanumeric character becomes a space
/// - number words become digits ("press seven" → "press 7"), including
///   compounds ("twenty one" → "21")
/// - collapse whitespace
public func normalizeText(_ text: String) -> String {
    let lowered = text.lowercased()
    var tokens: [String] = []
    for character in lowered {
        if character.isLetter || character.isNumber {
            tokens.append(String(character))
        } else {
            tokens.append(" ")
        }
    }
    let words = tokens.joined().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    var out = [String]()
    var index = 0
    while index < words.count {
        let word = words[index]
        if let digit = NUMBER_WORDS[word] {
            // Compound tens: "twenty one" → "21".
            if Int(word) != nil && index + 1 < words.count,
               let next = NUMBER_WORDS[words[index + 1]],
               digit == "20" || digit == "30" || digit == "40" || digit == "50"
                   || digit == "60" || digit == "70" || digit == "80" || digit == "90",
               let unit = Int(next), unit > 0, unit < 10 {
                out.append(String(Int(digit)! + unit))
                index += 2
                continue
            }
            out.append(digit)
            index += 1
            continue
        }
        out.append(word)
        index += 1
    }
    return out.joined(separator: " ")
}

/// Word-error rate: Levenshtein distance over normalised word sequences,
/// divided by the reference word count. Clamped at 1.0 for reporting sanity
/// (a fully wrong long transcript can otherwise exceed it).
public func wordErrorRate(reference: String, hypothesis: String) -> Double {
    let ref = normalizeText(reference).split(separator: " ").map(String.init)
    let hyp = normalizeText(hypothesis).split(separator: " ").map(String.init)
    if ref.isEmpty { return hyp.isEmpty ? 0 : 1 }
    if hyp.isEmpty { return 1 }
    var previous = Array(0...hyp.count)
    var current = [Int](repeating: 0, count: hyp.count + 1)
    for i in 1...ref.count {
        current[0] = i
        for j in 1...hyp.count {
            let cost = ref[i - 1] == hyp[j - 1] ? 0 : 1
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
        }
        swap(&previous, &current)
    }
    return min(1.0, Double(previous[hyp.count]) / Double(ref.count))
}

/// Exact match after normalisation.
public func exactMatch(reference: String, hypothesis: String) -> Bool {
    normalizeText(reference) == normalizeText(hypothesis)
}

/// Word-overlap similarity in [0, 1] — the echo-mitigation measure.
public func wordOverlap(_ left: String, _ right: String) -> Double {
    let a = Set(normalizeText(left).split(separator: " ").map(String.init))
    let b = Set(normalizeText(right).split(separator: " ").map(String.init))
    if a.isEmpty && b.isEmpty { return 1 }
    if a.isEmpty || b.isEmpty { return 0 }
    let common = a.intersection(b).count
    return 2 * Double(common) / Double(a.count + b.count)
}