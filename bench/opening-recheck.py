# Variant: remembered pieces without an opening (or ending) don't stop the
# search for one among the neighbours.
import sys
p = sys.argv[1]; s = open(p).read()
old = "let mainFound = hits.contains { $0.kind == main } || !patterns.contains { $0.kind == main }"
assert old in s
s = s.replace(old, "let mainFound = hits.contains { $0.kind == main }")
open(p, 'w').write(s)
