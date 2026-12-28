#!/usr/bin/env bash
set -euo pipefail

usage="usage: maps.sh <kirigami-jar>"
jar="$(cd "$(dirname "${1:?$usage}")" && pwd)/$(basename "$1")"

root="$(cd "$(dirname "$0")/.." && pwd)"
java="${JAVA:-/opt/homebrew/opt/openjdk@25/bin/java}"
dir="$root/servers/runs/maps-$(date +%s)"
export HEAP="${HEAP:-4G}"
export JVM_ARGS="-Dkirigami.minParallelItems=0 -Dkirigami.minSpeculativeJobs=0 -Dkirigami.region.scheduledTicks=true -Dmtprobe.slowMaps=true ${EXTRA_ARGS:-}"

mkdir -p "$dir/plugins" "$dir/probe" "$dir/world/datapacks/maps/data/maps/function"
cat > "$dir/server.properties" <<EOF
level-type=minecraft\:flat
generator-settings={"biome"\:"minecraft\:plains","layers"\:[{"block"\:"minecraft\:air","height"\:1}],"lakes"\:false,"features"\:false,"structure_overrides"\:[]}
spawn-protection=0
online-mode=false
pause-when-empty-seconds=-1
server-port=${PORT:-25590}
EOF

cp "$root/farms/mtdet/pack.mcmeta" "$dir/world/datapacks/maps/"
functions="$dir/world/datapacks/maps/data/maps/function"
map() {
  echo "{id:\"minecraft:filled_map\",components:{\"minecraft:map_id\":$1}}"
}
frames=0
for x in $(seq -60 6 60); do
  echo "fill $x 100 -60 $x 100 60 stone" >> "$functions/build.mcfunction"
  echo "fill $x 100 -60 $x 100 60 air" >> "$functions/break.mcfunction"
  for z in $(seq -60 6 60); do
    echo "summon item_frame $x 101 $z {Pos:[${x}d,101d,${z}d],block_pos:[I;$x,101,$z],Facing:1b,Item:$(map $((frames % 4)))}" >> "$functions/frames.mcfunction"
    frames=$((frames + 1))
  done
done
paper="$(printf '{Slot:%sb,id:"minecraft:paper"},' 0 1 2 3 5 6 7 8)"
craft_rounds=3
crafters=0
cells=()
for x in 0 256 512 768; do
  for z in 0 256 512; do
    cells+=("$x $z")
    echo "summon zombie $x 100 $z {NoAI:1b,NoGravity:1b,PersistenceRequired:1b,Invulnerable:1b,equipment:{mainhand:$(map 0)}}" >> "$functions/mobs.mcfunction"
    for i in $(seq 0 3); do
      echo "setblock $((x + i * 2)) 121 $z air" >> "$functions/craft.mcfunction"
      echo "setblock $((x + i * 2)) 120 $z air" >> "$functions/craft.mcfunction"
      echo "setblock $((x + i * 2)) 120 $z crafter{Items:[{Slot:4b,id:\"minecraft:filled_map\",components:{\"minecraft:map_id\":$i,\"minecraft:custom_data\":{crafter:$crafters}}},${paper%,}]}" >> "$functions/craft.mcfunction"
      echo "setblock $((x + i * 2)) 121 $z redstone_block" >> "$functions/craft.mcfunction"
      crafters=$((crafters + 1))
    done
  done
done

(cd "$dir" && "$java" -Dpaperclip.patchonly=true -jar "$jar" > /dev/null)
"${java%java}javac" -proc:none -nowarn -cp "$(find "$dir/libraries" "$dir/versions" -name '*.jar' | tr '\n' ':')" -d "$dir/probe" "$root"/plugins/mtprobe/src/mtprobe/*.java
cp "$root/plugins/mtprobe/src/plugin.yml" "$dir/probe/"
"${java%java}jar" cf "$dir/plugins/mtprobe.jar" -C "$dir/probe" .

srv() {
  "$root/scripts/server.sh" "$@"
}
fail() {
  echo "$1, see $dir/console.log" >&2
  grep -E "Exception|ERROR" "$dir/console.log" | sort | uniq -c | sort -rn | head -10 >&2 || true
  kill -9 "$(cat "$dir/server.pid" 2> /dev/null)" 2> /dev/null || true
  exit 1
}
reached() {
  srv cmd "$dir" "say $1" || fail "The server died before $1"
  for _ in $(seq 1 30); do
    grep -q "\[Server\] $1" "$dir/console.log" && return 0
    sleep 1
  done
  fail "The server stopped ticking before $1"
}
expect_count() {
  local before
  before="$(grep -ci "count: $1\$" "$dir/console.log" || true)"
  srv cmd "$dir" "execute if entity $2"
  for _ in $(seq 1 30); do
    [ "$(grep -ci "count: $1\$" "$dir/console.log" || true)" -gt "$before" ] && return 0
    sleep 1
  done
  fail "Expected $1 of $2"
}
stop_server() {
  if srv stop "$dir" 2>&1 | grep -q "did not stop"; then
    fail "The server did not stop"
  fi
  if grep -qE "Exception|[a-z]Error\b" "$dir/console.log"; then
    fail "The server logged exceptions"
  fi
}

trap 'srv stop "$dir"' EXIT
srv start "$dir" "$jar" > /dev/null
srv cmd "$dir" "mtprobe maps"
reached "maps-created"
stop_server

srv start "$dir" "$jar" > /dev/null
srv cmd "$dir" "forceload add -64 -64 63 63"
for cell in "${cells[@]}"; do
  srv cmd "$dir" "forceload add $cell"
done
sleep 3
srv cmd "$dir" "function maps:mobs"
reached "mobs-ticked"
expect_count "${#cells[@]}" "@e[type=zombie]"
for round in $(seq "$craft_rounds"); do
  srv cmd "$dir" "function maps:craft"
  for _ in $(seq 1 60); do
    srv cmd "$dir" "execute store result storage maps:crafted count int 1 if entity @e[type=item]"
    srv cmd "$dir" "execute if data storage maps:crafted {count:$crafters} run say crafted-$round"
    sleep 1
    grep -q "\[Server\] crafted-$round\$" "$dir/console.log" && break
  done
  grep -q "\[Server\] crafted-$round\$" "$dir/console.log" || fail "The crafters did not extend $crafters maps in round $round"
  srv cmd "$dir" "kill @e[type=item]"
done
srv cmd "$dir" "mtbench bots add 24 circle 4"
sleep 3
expect_count 24 "@a"
for round in 1 2 3; do
  srv cmd "$dir" "function maps:build"
  srv cmd "$dir" "function maps:frames"
  expect_count "$frames" "@e[type=item_frame]"
  sleep 3
  srv cmd "$dir" "function maps:break"
  for _ in $(seq 1 60); do
    srv cmd "$dir" "execute unless entity @e[type=item_frame] run say broken-$round"
    sleep 1
    grep -q "\[Server\] broken-$round" "$dir/console.log" && break
  done
  grep -q "\[Server\] broken-$round" "$dir/console.log" || fail "Item frames did not break in round $round"
  srv cmd "$dir" "kill @e[type=item]"
done
srv cmd "$dir" "mtprobe"
reached "finished"

grep -q "mtprobe overlaps=0 offThread=0 .*MapInitializeEvent=$((4 + crafters * craft_rounds))\b" "$dir/console.log" || fail "The maps were not loaded or created exactly once"
stop_server
trap - EXIT
echo "Maps OK: $frames framed maps, ${#cells[@]} map-holding mobs and $((crafters * craft_rounds)) maps extended by crafters, no exceptions"
