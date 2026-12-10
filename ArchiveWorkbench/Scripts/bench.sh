#!/bin/bash
# Measures the engine on the benchmark corpus and prints, for every archive,
# the median of each operation. Usage: Scripts/bench.sh [repeat]
#
# The corpus is made once by bench_corpus.py (which needs python3) under
# build/bench/corpus, about 2.3 GB. Every run's raw lines are kept beside it.
set -euo pipefail
cd "$(dirname "$0")/.."
export REPEAT="${1:-3}"
ROOT="$PWD"
CORPUS="$ROOT/build/bench/corpus"
export MACUNZIP_7ZZ="$ROOT/App/Binaries/7zz"

./Scripts/prepare_7zz.sh > /dev/null
if [ ! -f "$CORPUS/7z-500x1m-solid.7z" ]; then
  python3 Scripts/bench_corpus.py "$CORPUS"
fi
(cd Packages/ArchiveKit && swift build -c release --product archivekit-bench > /dev/null)
BIN="$ROOT/Packages/ArchiveKit/.build/release/archivekit-bench"
OUT="$ROOT/build/bench/$(date +%Y%m%d-%H%M%S).jsonl"

run() { "$BIN" "$1" "$CORPUS/$2" ${3:-} >> "$OUT" 2>&1 || echo "  $2: exit $?"; }
for a in small.zip gbk-names.zip zip-10k.zip zip-100k.zip zip-1000x1m.zip zip-single-512m.zip tar-50k.tar tar-50k.tar.gz; do
  run all "$a"
done
run all enc-aes.zip test123
run all enc-zipcrypto.zip test123
run all enc-7z.7z secret
for a in 7z-50k.7z 7z-500x1m-solid.7z; do run all "$a"; done
# Listed again through the persistent cache: run 0 is cold, the rest are not.
for a in 7z-50k.7z tar-50k.tar.gz tar-50k.tar; do run reopen "$a"; done

grep '^median' "$OUT"
echo "raw lines: $OUT"
