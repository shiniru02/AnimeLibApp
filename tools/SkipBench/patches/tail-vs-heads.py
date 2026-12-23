# Variant: no ending at the end of the episode? The song may be the
# neighbours' opening (One Piece 1156): the end is compared with their start.
import sys
p = sys.argv[1]; s = open(p).read()
old = "            let segs = Self.compare(target, near.refs.map(\\.features), part: part, notes: &notes)\n"
assert old in s
new = old.replace("let segs", "var segs") + '''            if part == .tail, !segs.contains(where: { $0.kind == .ending }) {
                let heads = await references(episodes: episodes, episode: episode, translation: t, part: .head)
                traffic += heads.traffic
                var crossNotes: [String] = []
                let cross = Self.compare(target, heads.refs.map(\\.features), part: .tail, notes: &crossNotes).filter { $0.kind == .ending }
                if !cross.isEmpty {
                    log("Пропуски: конец: песня из начала соседних серий \\(Self.describe(cross))")
                    segs = Self.merge(segs + cross)
                }
            }
'''
s = s.replace(old, new)
open(p, 'w').write(s)
