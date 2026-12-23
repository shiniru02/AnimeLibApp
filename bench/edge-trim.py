# Variant: the ends of a long shared stretch are moved in to where one second
# on its own line still sounds the same (0.7+), so a few weakly alike seconds
# of the next part (a preview's music) don't stick to the ending.
import sys
p = sys.argv[1]; s = open(p).read()
old = """            let longOnes = longRuns(sim, na: target.count, nb: ref.count, minRows: Int(20 / step))
"""
assert old in s
new = """            let longOnes = longRuns(sim, na: target.count, nb: ref.count, minRows: Int(20 / step)).map { trimEdges(sim, nb: ref.count, $0) }
"""
s = s.replace(old, new)
old2 = "    /// For the log when nothing long was found: the closest 20 s."
assert old2 in s
s = s.replace(old2, """    nonisolated static func trimEdges(_ sim: [Float], nb: Int, _ r: Run, strict: Float = 0.7) -> Run {
        let k = r.bFrom - r.aFrom
        func sec(_ i: Int) -> Float {
            var s: Float = 0, n: Float = 0
            for j in i..<(i + 4) where j + k >= 0 && j + k < nb && j * nb + j + k < sim.count { s += sim[j * nb + j + k]; n += 1 }
            return n > 0 ? s / n : 0
        }
        var a = r.aFrom, b = r.aTo
        while a < b - 8, sec(a) < strict { a += 1 }
        while b > a + 8, sec(b - 3) < strict { b -= 1 }
        return Run(aFrom: a, aTo: b, bFrom: a + k, bTo: b + k, score: r.score)
    }

""" + old2)
open(p, 'w').write(s)
