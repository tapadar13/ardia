#!/bin/bash
set -uo pipefail
kit=$(mktemp -d); mv "${PWD:?}/random-fix-job.sh" "$kit/" 2>/dev/null || true; SECONDS=0; here=$PWD
git log -1 --format='CODE %H %s'
echo "CODE ardia-state tree $(git rev-parse HEAD:crates/ardia-state)"
cargo test --locked -p ardia-state --test integration --no-run --message-format=json 2> "$kit/build.txt" > "$kit/build.json" || { tail -30 "$kit/build.txt"; exit 1; }
bin=$(python3 -c 'import json,sys
for l in open(sys.argv[1]):
    d=json.loads(l) if l.startswith("{") else {}
    if d.get("executable") and d.get("target",{}).get("name")=="integration": print(d["executable"])' "$kit/build.json" | tail -1)
[ -x "$bin" ] || { echo "no test binary"; exit 1; }
n=$(nproc); echo "BUILT | $SECONDS s | $n processors"
cd crates/ardia-state || exit 1
name=action_sequences::any_sequence_of_actions_keeps_the_state_consistent
: > "$kit/kinds"; round=0; found=0; clean=0; cases=3000
show() {
  echo "FOUND in $(basename "$1"), exit $2, $(wc -l < "$1") lines"
  echo "--- FIRST MESSAGE"; grep -am1 -A6 'panicked at' "$1" | cut -c1-3000
  echo "--- END OF THE OUTPUT"
  at=$(grep -an 'minimal failing input\|Test failed' "$1" | head -1 | cut -d: -f1)
  if [ -n "$at" ]; then tail -n +"$((at > 8 ? at - 8 : 1))" "$1" | head -c 60000; else tail -n 80 "$1" | head -c 30000; fi
  echo "--- END OF THE FIND"
}
while read -r action seed; do
  rm -rf tests/proptest-regressions; mkdir -p tests/proptest-regressions
  echo "cc $seed" > tests/proptest-regressions/action_sequences.txt
  code=0; ARDIA_STATE_CASES=1 timeout 120 "$bin" --exact "$name" > "$kit/seed.txt" 2>&1 || code=$?
  echo "SEED $action ${seed:0:8} exit $code | $(grep -am1 "^Test failed" "$kit/seed.txt" | cut -c1-200)"
done <<'SEEDS'
CloseWindow 4a576a5538c34d142fe448d42a1dfe16b3c969d7e2fcbec47c052f2193ecf0d0
CloseWindow b3bd98282727d23d515c64aec580bba06d4f2a47c3ac0da008914d6ad4579f2b
CloseWindow d2a108c8846342e36631ce75dd90c7860c46cfd520ebbd511162bcb746234ec0
CloseWindow d77cc4b52a23e1869786c8bcbe3619fc48d8ee6732ce78d8369d227ea3890ddd
CloseWindow bc0b9287a71bdb3729eb1b280a498f6fddf104492d2efa658161a97158f846b0
CloseWindow d6425433740f3fc0886fe1cd0f552df2077db36f741b30c01db720f3dc7eefd6
CloseWindow 3f5b0c0ddba692da58fd6b25f12eefaa2c88a018f420f5296859d06934063660
CloseWindow 8a7ba17522bc42a6f28e30e71a12d6bccfed328d0b4c6f998eab727b057fc3f5
CloseWindow e77095394e505e3c5ba2e165c027439ed6820f62185d7ff06a18c1661416c3d4
CloseWindow e91e016a6b8c24db368e35089c63dba2091a350c835f70e7d8c1b5a588b1aa62
CloseWindow 19856c4c6c878857b526da673ac269476aed0bd78c58d6598acf7db3fb9c41ed
CloseWindow 0ebe16e7dda3abfec539c026bb704d5b6337219811f4392c4664716d6734c573
SplitLinkTab c06455095c4f7f54d24e4e4a83a4bbe84dc6e276a2faeff5f80e8220d981b2ff
MoveGroupToProfile 62f16c573b0b59ec0d310be5d550e2cbeb8fadc3113ef48b15036b80de6ed1f9
CloseSyncedTabs 36d19f978837b91bfa0561c99e855c1ff72c75ec908c790e81f16d63d84f6365
CleanUpTabs d900a94edd6db3e6387751bc421b12eecbac313367290a1e7260003630d56733
TearOffTabs f5f4cb36d2df2daa392728243c4479793f2ca467637cab01e39212dfb29b2b22
Ungroup 408ea000e58943a65127578af275c791d061d85f54e1a0e1a83ae419bcf83f16
CloseTabs 18d9aa5ecb2addba944901858e9fbf8aa840c6a63810c9e13bc0ccb32b185b11
UpdateGroup 30c148f42c042c943e8a51468494bd9565561925201df69d480285928dd2595e
MoveTab df8098cf694b815c55314f759ac820f7833ebb119766971de3ba2e4e081f5519
Ungroup 73603f88b127cacd648890bbd77dbcfbdc4d0b161b1cf1fad7fcc44e0871d7ec
Ungroup 3eae9fa25a3f06e907a7650bd7bb9f718f43843141657eee7164c19f1860db7b
CloseTabs 47e50ceab576e6263ab6688204ea20c03770f6565480a28355a512599195084e
CreateGroup 9e7f10868df8c9d580e2d5b84013ce4cb60b212c989e167ee35eb036c9e4dccd
CleanUpTabs 06b23b7cd505953d53edee4febf32a1f94bef1a5da532a57ad82405bd8f6749b
SEEDS
echo "SEEDS DONE | $SECONDS s"
begin=$SECONDS
while [ $((SECONDS - begin)) -lt "${LIMIT:-1200}" ]; do
  rm -rf tests/proptest-regressions
  round=$((round + 1)); pids=()
  for i in $(seq "$n"); do ARDIA_KNOWN=$kit/known-$i ARDIA_STATE_CASES=$cases timeout 1200 "$bin" --exact "$name" > "$kit/$round-$i.txt" 2>&1 & pids+=($!); done
  for i in $(seq "$n"); do code=0; wait "${pids[$((i - 1))]}" || code=$?
    if [ $code = 0 ] && grep -aq "1 passed" "$kit/$round-$i.txt"; then clean=$((clean + cases)); else found=$((found + 1)); f=$kit/$round-$i.txt; echo "FOUND in round $round process $i exit $code | $(grep -am1 "^Test failed" "$f" | cut -c1-300)"; grep -am1 "^cc " "$f"; kind=""$(grep -am1 "^Test failed" "$f" | sed -E "s/^Test failed: ([A-Za-z]+).*(lost|cut|changed|failed).*/\1 \2/"); [ -n "${kind#address compared: }" ] || kind="rule $(grep -am1 -A1 "panicked at" "$f" | tail -1 | cut -c1-80)"; if grep -qxF "$kind" "$kit/kinds"; then echo "same kind as before: $kind"; else echo "$kind" >> "$kit/kinds"; echo "NEW KIND $kind"; show "$f" $code; fi; fi
  done
  cat tests/proptest-regressions/action_sequences.txt 2>/dev/null | grep "^cc " | sed "s/^/SEEDLINE /"
  echo "KNOWN blank copies so far: $(cat "$kit"/known-* 2>/dev/null | sort | uniq -c | tr -s " " | tr "\n" ";")"
  echo "ROUND $round | $clean sequences clean | $found found | $SECONDS s"
done
cd "$here" || exit 1
git status --porcelain --untracked-files=all | sed -n 's/^?? //p' | grep regressions | while read -r f; do echo "SEED FILE $f"; grep -av '^#' "$f"; done
echo "RESULT $clean sequences clean, $found processes failed | $SECONDS s"
