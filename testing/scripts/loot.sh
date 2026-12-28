#!/usr/bin/env bash
set -euo pipefail

usage="usage: loot.sh <kirigami-jar>"
jar="$(cd "$(dirname "${1:?$usage}")" && pwd)/$(basename "$1")"

root="$(cd "$(dirname "$0")/.." && pwd)"
run="$root/servers/runs/loot-$(date +%s)-$$"
dir="$run"
export HEAP="${HEAP:-4G}"

data="$run/world/datapacks/maps/data/maps"
mkdir -p "$data/function" "$data/loot_table"
cp "$root/farms/mtdet/pack.mcmeta" "$dir/world/datapacks/maps/"
cat > "$dir/server.properties" <<EOF
level-seed=loot
level-type=minecraft\:flat
generator-settings={"biome"\:"minecraft\:plains","layers"\:[{"block"\:"minecraft\:stone","height"\:1}],"lakes"\:false,"features"\:false,"structure_overrides"\:["minecraft\:villages"]}
online-mode=false
pause-when-empty-seconds=-1
server-port=${PORT:-25593}
EOF

per_mob=500
rounds=3
mobs=0
cat > "$data/loot_table/maps.json" <<EOF
{"type":"minecraft:entity","random_sequence":"maps:maps","pools":[{"rolls":100000,"entries":[{"type":"minecraft:item","name":"minecraft:stone","condition":{"type":"minecraft:random_chance","chance":0}}]},{"rolls":$per_mob,"entries":[{"type":"minecraft:item","name":"minecraft:buried_treasure_map","modifier":[{"type":"minecraft:exploration_map","destination":"#minecraft:village","skip_existing_chunks":false}]}]}]}
EOF
for x in 0 256 512 768; do
  for z in 0 256 512; do
    mobs=$((mobs + 1))
    echo "forceload add $x $z" >> "$data/function/load.mcfunction"
    echo "summon zombie $x 100 $z {NoAI:1b,NoGravity:1b,PersistenceRequired:1b,Health:1f,DeathLootTable:\"maps:maps\"}" >> "$data/function/mobs.mcfunction"
  done
done
echo "execute as @e[type=zombie] run data merge entity @s {Fire:100s}" >> "$data/function/mobs.mcfunction"
total=$((mobs * per_mob * rounds))

srv() {
  "$root/scripts/server.sh" "$@"
}
fail() {
  echo "$1, see $dir/console.log" >&2
  kill -9 "$(cat "$dir/server.pid" 2> /dev/null)" 2> /dev/null || true
  exit 1
}

create_loot() {
  dir="$1"
  export JVM_ARGS="$2 ${EXTRA_ARGS:-}"
  trap 'srv stop "$dir"' EXIT
  srv start "$dir" "$jar" > /dev/null
  srv cmd "$dir" "function maps:load"
  sleep 5
  for round in $(seq "$rounds"); do
    srv cmd "$dir" "function maps:mobs"
    for _ in $(seq 1 60); do
      srv cmd "$dir" "execute unless entity @e[type=zombie] if entity @e[type=item] run say dropped-$round"
      sleep 1
      grep -q "\[Server\] dropped-$round" "$dir/console.log" && break
    done
    grep -q "\[Server\] dropped-$round" "$dir/console.log" || fail "The maps did not drop in round $round"
    srv cmd "$dir" "execute store result storage maps:$round count int 1 if entity @e[type=item]"
    srv cmd "$dir" "data get storage maps:$round count"
    srv cmd "$dir" "kill @e[type=item]"
    for _ in $(seq 1 60); do
      grep -q "Storage maps:$round has the following contents" "$dir/console.log" && break
      sleep 1
    done
    grep -q "Storage maps:$round has the following contents: $((total / rounds))\$" "$dir/console.log" || fail "Not all $((total / rounds)) maps dropped in round $round"
  done
  if srv stop "$dir" 2>&1 | grep -q "did not stop"; then
    fail "The server did not stop"
  fi
  trap - EXIT
  if grep -qE "Exception|[a-z]Error\b" "$dir/console.log"; then
    fail "The server logged exceptions"
  fi
}
random_state() {
  gunzip -c "$1/world/data/minecraft/random_sequences.dat"
}

cp -R "$run" "$run-serial"
create_loot "$run" "-Dkirigami.minParallelItems=0 -Dkirigami.minSpeculativeJobs=0"
maps="$(find "$run/world/data/minecraft/maps" -name '[0-9]*.dat' | wc -l | tr -d ' ')"
[ "$maps" = "$total" ] || fail "Expected $total maps with their own ID, found $maps"
create_loot "$run-serial" "-Dkirigami.regionTicking=false"
[ -s "$run/world/data/minecraft/random_sequences.dat" ] || fail "The server saved no loot random sequence"
cmp <(random_state "$run") <(random_state "$run-serial") || fail "The loot random sequence differs from a serial run"
echo "Loot OK: $total maps with their own ID and the same random sequence as a serial run from $mobs cells"
