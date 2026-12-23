# Variant: the end is read from 4:30 before the end, not 3:30: in One Piece
# 1100-1119 the ending starts earlier than that and its start was cut off.
import sys
p = sys.argv[1]; s = open(p).read()
old = "nonisolated static let tailLength: Double = 210"
assert old in s
s = s.replace(old, "nonisolated static let tailLength: Double = 270")
open(p, 'w').write(s)
