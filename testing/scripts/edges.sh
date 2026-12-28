#!/usr/bin/env bash
set -euo pipefail

usage="usage: edges.sh <kirigami-jar>"
jar="$(cd "$(dirname "${1:?$usage}")" && pwd)/$(basename "$1")"

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="$root/servers/runs/edges-$(date +%s)-$$"
export HEAP="${HEAP:-4G}"
export JVM_ARGS="-Dkirigami.minParallelItems=0 -Dkirigami.minSpeculativeJobs=0 ${EXTRA_ARGS:-}"

functions="$dir/world/datapacks/edges/data/edges/function"
mkdir -p "$functions"
cp "$root/farms/mtdet/pack.mcmeta" "$dir/world/datapacks/edges/"
cat > "$dir/server.properties" <<EOF
level-type=minecraft\:flat
generator-settings={"biome"\:"minecraft\:plains","layers"\:[{"block"\:"minecraft\:air","height"\:1}],"lakes"\:false,"features"\:false,"structure_overrides"\:[]}
online-mode=false
pause-when-empty-seconds=-1
server-port=${PORT:-25592}
EOF

per_cell=200
cells=0
for x in 0 256 512 768; do
  for z in 0 256 512; do
    cells=$((cells + 1))
    echo "forceload add $x $z" >> "$functions/load.mcfunction"
    for i in $(seq "$per_cell"); do
      echo "summon item $((x + 8)) 100 $((z + 8)) {Item:{id:\"minecraft:stone\"},NoGravity:1b,PickupDelay:32767,Motion:[$((i % 5 + 4))d,0d,0d]}" >> "$functions/items.mcfunction"
    done
  done
done
total=$((cells * per_cell))

srv() {
  "$root/scripts/server.sh" "$@"
}
fail() {
  echo "$1, see $dir/console.log" >&2
  grep -E "Exception|ERROR" "$dir/console.log" | sed -E 's/^\[[^]]*\]: //' | sort | uniq -c | sort -rn | head -10 >&2 || true
  kill -9 "$(cat "$dir/server.pid" 2> /dev/null)" 2> /dev/null || true
  exit 1
}

trap 'srv stop "$dir"' EXIT
srv start "$dir" "$jar" > /dev/null
srv cmd "$dir" "function edges:load"
sleep 5
for round in 1 2 3 4 5; do
  srv cmd "$dir" "function edges:items"
  for _ in $(seq 1 60); do
    srv cmd "$dir" "execute unless entity @e[type=item,x=0,z=0,dx=15,dy=200,dz=15] run say moved-$round"
    sleep 1
    grep -q "\[Server\] moved-$round" "$dir/console.log" && break
  done
  grep -q "\[Server\] moved-$round" "$dir/console.log" || fail "The items did not leave their chunks in round $round"
  srv cmd "$dir" "execute store result storage edges:$round count int 1 if entity @e[type=item]"
  srv cmd "$dir" "data get storage edges:$round count"
  srv cmd "$dir" "kill @e[type=item]"
  for _ in $(seq 1 60); do
    grep -q "Storage edges:$round has the following contents" "$dir/console.log" && break
    sleep 1
  done
  grep -q "Storage edges:$round has the following contents: $total\$" "$dir/console.log" || fail "Not all $total items survived round $round"
done
if srv stop "$dir" 2>&1 | grep -q "did not stop"; then
  fail "The server did not stop"
fi
trap - EXIT
if grep -qE "Exception|ERROR\]|Could not (add|remove) entity" "$dir/console.log"; then
  fail "The server logged errors"
fi
echo "Edges OK: $((total * 5)) items left ticking chunks in $cells cells, none lost"
