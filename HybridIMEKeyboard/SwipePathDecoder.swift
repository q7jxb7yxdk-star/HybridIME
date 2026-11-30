import Foundation

struct SwipePoint: Sendable, Equatable {
    let x: Double
    let y: Double
}

struct SwipeKey: Sendable, Equatable {
    let letter: String
    let x: Double
    let y: Double
}

struct SwipeWord: Sendable, Equatable {
    let text: String
    let weight: Int
}

struct SwipeCodeMatch: Sendable, Equatable {
    let code: String
    /// Lower scores indicate a closer geometric match, in key-spacing units.
    let score: Double
}

/// A bounded, offline geometric matcher shared by English words and Cangjie codes.
/// Repeated letters share a key center. Without timing or explicit separators,
/// collinear roots and repeated roots can be ambiguous; candidates retain that ambiguity.
struct SwipePathDecoder {
    private struct Geometry {
        let points: [SwipePoint]
        let turns: [SwipePoint]
        let keys: [String: SwipePoint]
        let spacing: Double
        let length: Double
    }

    private struct Template {
        let text: String
        let points: [SwipePoint]
        let length: Double
        let endpointScore: Double
        let weight: Int
    }

    private static let sampleCount = 24
    private static let maximumTemplates = 768

    /// Compare an English word without rankCodes' five-root Cangjie limit.
    static func geometricScore(path: [SwipePoint], keys: [SwipeKey], text: String) -> Double? {
        let normalized = text.lowercased()
        guard isLetters(normalized), normalized.count <= 24,
              let geometry = geometry(path: path, keys: keys),
              let template = shortlist([(normalized, 0)], geometry: geometry).first else { return nil }
        return score(template, geometry: geometry)
    }

    static func prefersCangjie(chineseScore: Double, englishScore: Double?) -> Bool {
        guard chineseScore.isFinite, chineseScore <= 0.50 else { return false }
        // A nearly exact turn through a root distinguishes dup from dip/diop, even
        // though the remaining collinear keys share a template. Equal paths stay English.
        let margin = chineseScore <= 0.10 ? 0.05 : 0.10
        return englishScore.map { $0 > chineseScore + margin } ?? true
    }

    /// Preserve letters crossed through key centers for an explicit Shift-Space request.
    /// Segment intersections retain intervening keys even in sparse/coalesced samples.
    static func lettersCrossed(path: [SwipePoint], keys: [SwipeKey]) -> String {
        guard let geometry = geometry(path: path, keys: keys) else { return "" }
        let radius = geometry.spacing * 0.20
        var result = ""
        for (start, end) in zip(path, path.dropFirst()) {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let lengthSquared = dx * dx + dy * dy
            let crossings = geometry.keys.compactMap { letter, center -> (String, Double)? in
                let ox = start.x - center.x
                let oy = start.y - center.y
                let c = ox * ox + oy * oy - radius * radius
                if c <= 0 { return (letter, 0) }
                guard lengthSquared > 0 else { return nil }
                let b = ox * dx + oy * dy
                let discriminant = b * b - lengthSquared * c
                guard discriminant >= 0 else { return nil }
                let entry = (-b - sqrt(discriminant)) / lengthSquared
                guard (0...1).contains(entry) else { return nil }
                return (letter, entry)
            }.sorted {
                if $0.1 != $1.1 { return $0.1 < $1.1 }
                return $0.0 < $1.0
            }
            for (letter, _) in crossings where result.last.map(String.init) != letter {
                result += letter
            }
        }
        return result
    }

    static func rank(
        path: [SwipePoint],
        keys: [SwipeKey],
        words: [SwipeWord],
        limit: Int
    ) -> [SwipeWord] {
        guard !Task.isCancelled, limit > 0, let geometry = geometry(path: path, keys: keys) else { return [] }
        var weights: [String: Int] = [:]
        for word in words {
            guard !Task.isCancelled else { return [] }
            let text = word.text.lowercased()
            guard isLetters(text), text.count <= 24 else { continue }
            weights[text] = max(weights[text] ?? 0, max(0, word.weight))
        }
        let templates = shortlist(
            weights.lazy.map { ($0.key, $0.value) }, geometry: geometry
        )
        guard !Task.isCancelled else { return [] }
        var matches: [(SwipeWord, Double)] = []
        for template in templates {
            guard !Task.isCancelled else { return [] }
            let score = score(template, geometry: geometry)
            guard score <= 2.4 else { continue }
            // Frequency breaks close geometric ties without overpowering path shape.
            let prior = min(log1p(Double(template.weight)), 12) * 0.018
            matches.append((SwipeWord(text: template.text, weight: template.weight), score - prior))
        }
        guard !Task.isCancelled else { return [] }
        matches.sort {
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            return $0.0.text < $1.0.text
        }
        guard !Task.isCancelled else { return [] }
        return Array(matches.prefix(min(limit, maximumTemplates)).map(\.0))
    }

    static func rankCodes(
        path: [SwipePoint],
        keys: [SwipeKey],
        codes: [String],
        limit: Int
    ) -> [SwipeCodeMatch] {
        guard !Task.isCancelled, limit > 0, let geometry = geometry(path: path, keys: keys) else { return [] }
        var normalized: Set<String> = []
        for code in codes {
            guard !Task.isCancelled else { return [] }
            let text = code.lowercased()
            if isLetters(text), text.count <= 5 { normalized.insert(text) }
        }
        let templates = shortlist(normalized.lazy.map { ($0, 0) }, geometry: geometry)
        guard !Task.isCancelled else { return [] }
        var matches: [SwipeCodeMatch] = []
        for template in templates {
            guard !Task.isCancelled else { return [] }
            let matchScore = score(template, geometry: geometry)
            if matchScore <= 1.8 {
                matches.append(SwipeCodeMatch(code: template.text, score: matchScore))
            }
        }
        guard !Task.isCancelled else { return [] }
        matches.sort {
            if $0.score != $1.score { return $0.score < $1.score }
            return $0.code < $1.code
        }
        guard !Task.isCancelled else { return [] }
        return Array(matches.prefix(min(limit, maximumTemplates)))
    }

    private static func geometry(path: [SwipePoint], keys: [SwipeKey]) -> Geometry? {
        guard path.count >= 2, path.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            return nil
        }
        var keyPoints: [String: SwipePoint] = [:]
        for key in keys where key.x.isFinite && key.y.isFinite {
            let letter = key.letter.lowercased()
            guard letter.count == 1, isLetters(letter) else { continue }
            keyPoints[letter] = SwipePoint(x: key.x, y: key.y)
        }
        guard keyPoints.count >= 2 else { return nil }
        let positions = Array(keyPoints.values)
        let nearestDistances = positions.compactMap { point in
            positions.map { distance(point, $0) }.filter { $0 > 0.001 }.min()
        }.sorted()
        guard !nearestDistances.isEmpty else { return nil }
        let spacing = nearestDistances[nearestDistances.count / 2]
        guard spacing > 0.001 else { return nil }
        // Bound work for an unusually long touch stream while retaining both endpoints.
        let bounded = path.count <= 256 ? path : (0..<256).map {
            path[$0 * (path.count - 1) / 255]
        }
        let length = pathLength(bounded)
        guard length.isFinite else { return nil }
        return Geometry(
            points: resample(bounded), turns: turns(in: bounded, spacing: spacing),
            keys: keyPoints, spacing: spacing, length: length
        )
    }

    private static func shortlist<Entries: Sequence>(_ entries: Entries, geometry: Geometry) -> [Template]
    where Entries.Element == (String, Int) {
        guard let start = geometry.points.first, let end = geometry.points.last else { return [] }
        // The root is the worst retained candidate. The comparison exactly matches
        // the former full sort, so replacing the root preserves its best 768.
        func better(_ left: Template, _ right: Template) -> Bool {
            let lhs = left.endpointScore + abs(left.length - geometry.length) / geometry.spacing * 0.04
            let rhs = right.endpointScore + abs(right.length - geometry.length) / geometry.spacing * 0.04
            if lhs != rhs { return lhs < rhs }
            if left.weight != right.weight { return left.weight > right.weight }
            return left.text < right.text
        }
        var templates: [Template] = []
        for (text, weight) in entries {
            guard !Task.isCancelled else { return [] }
            guard let first = text.first, let last = text.last,
                  let firstPoint = geometry.keys[String(first)],
                  let lastPoint = geometry.keys[String(last)]
            else { continue }
            let startDistance = distance(start, firstPoint) / geometry.spacing
            let endDistance = distance(end, lastPoint) / geometry.spacing
            // Reject distant endpoints before constructing or resampling a template.
            guard startDistance <= 1.25, endDistance <= 1.25 else { continue }
            var points: [SwipePoint] = []
            var valid = true
            for letter in text {
                guard let point = geometry.keys[String(letter)] else {
                    valid = false
                    break
                }
                if points.last != point { points.append(point) }
            }
            guard valid else { continue }
            let length = pathLength(points)
            let endpointScore = (startDistance + endDistance) * 0.5
            let template = Template(
                text: text, points: points, length: length,
                endpointScore: endpointScore, weight: weight
            )
            if templates.count < maximumTemplates {
                templates.append(template)
                var child = templates.count - 1
                while child > 0 {
                    let parent = (child - 1) / 2
                    guard better(templates[parent], templates[child]) else { break }
                    templates.swapAt(parent, child)
                    child = parent
                }
            } else if better(template, templates[0]) {
                templates[0] = template
                var parent = 0
                while true {
                    let left = parent * 2 + 1
                    guard left < templates.count else { break }
                    let right = left + 1
                    let worseChild = right < templates.count && better(templates[left], templates[right])
                        ? right : left
                    guard better(templates[parent], templates[worseChild]) else { break }
                    templates.swapAt(parent, worseChild)
                    parent = worseChild
                }
            }
        }
        guard !Task.isCancelled else { return [] }
        templates.sort(by: better)
        return Task.isCancelled ? [] : templates
    }

    private static func score(_ template: Template, geometry: Geometry) -> Double {
        let ideal = resample(template.points)
        var shapeError = 0.0
        for (observed, expected) in zip(geometry.points, ideal) {
            shapeError += distance(observed, expected) / geometry.spacing
        }
        shapeError /= Double(sampleCount)
        // A modest length penalty tolerates small loops around repeated-letter keys.
        let lengthError = abs(template.length - geometry.length)
            / max(geometry.spacing, max(template.length, geometry.length))
        // Resampling alone barely distinguishes the bend at u in dup from i in dip.
        // Compare stable bends as well, without treating crossed collinear keys as roots.
        let expectedTurns = turns(in: template.points, spacing: geometry.spacing)
        let turnError: Double
        if geometry.turns.isEmpty && expectedTurns.isEmpty {
            turnError = 0
        } else if geometry.turns.isEmpty || expectedTurns.isEmpty {
            turnError = 0.5
        } else {
            func meanNearest(_ points: [SwipePoint], to targets: [SwipePoint]) -> Double {
                points.reduce(0) { total, point in
                    total + min(2, (targets.map { distance(point, $0) }.min() ?? 0) / geometry.spacing)
                } / Double(points.count)
            }
            turnError = (meanNearest(geometry.turns, to: expectedTurns)
                + meanNearest(expectedTurns, to: geometry.turns)) * 0.5
        }
        return shapeError + template.endpointScore * 0.65 + lengthError * 0.2 + turnError * 0.2
    }

    /// Simplify small jitter before extracting bends; keep the original bend positions.
    private static func turns(in points: [SwipePoint], spacing: Double) -> [SwipePoint] {
        guard points.count > 2 else { return [] }
        var retained: Set<Int> = [0, points.count - 1]
        var segments = [(0, points.count - 1)]
        let tolerance = spacing * 0.20
        while let (start, end) = segments.popLast() {
            guard end > start + 1 else { continue }
            let a = points[start]
            let b = points[end]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            var farthest = start
            var maximumDistance = tolerance
            for index in (start + 1)..<end {
                let point = points[index]
                let fraction = lengthSquared > 0
                    ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
                let projection = SwipePoint(x: a.x + fraction * dx, y: a.y + fraction * dy)
                let deviation = distance(point, projection)
                if deviation > maximumDistance {
                    farthest = index
                    maximumDistance = deviation
                }
            }
            if farthest != start {
                retained.insert(farthest)
                segments.append((start, farthest))
                segments.append((farthest, end))
            }
        }
        return retained.sorted().filter { $0 != 0 && $0 != points.count - 1 }.map { points[$0] }
    }

    private static func resample(_ points: [SwipePoint]) -> [SwipePoint] {
        guard let first = points.first else { return [] }
        let length = pathLength(points)
        guard length > 0.001 else { return Array(repeating: first, count: sampleCount) }
        let step = length / Double(sampleCount - 1)
        var result = [first]
        var segment = 1
        var previousDistance = 0.0
        var segmentLength = distance(points[0], points[1])
        for index in 1..<(sampleCount - 1) {
            let target = Double(index) * step
            while segment < points.count - 1 && previousDistance + segmentLength < target {
                previousDistance += segmentLength
                segment += 1
                segmentLength = distance(points[segment - 1], points[segment])
            }
            let fraction = segmentLength > 0 ? min(1, max(0, (target - previousDistance) / segmentLength)) : 0
            let a = points[segment - 1]
            let b = points[segment]
            result.append(SwipePoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction))
        }
        result.append(points[points.count - 1])
        return result
    }

    private static func pathLength(_ points: [SwipePoint]) -> Double {
        guard points.count > 1 else { return 0 }
        return zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    private static func distance(_ a: SwipePoint, _ b: SwipePoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }

    private static func isLetters(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (97...122).contains($0) }
    }
}
