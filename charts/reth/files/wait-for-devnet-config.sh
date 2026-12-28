spec=/data/devnet
new=/data/devnet.new
started=$(date +%s)
# A shell running as PID 1 ignores SIGTERM unless it traps it.
trap 'exit 143' TERM

fetch() {
  wget -q -T 30 -O "$new/$1" "$2" 2>/tmp/error && return
  problem="$1: $(tail -n 1 /tmp/error)"
  return 1
}

# Prints the block time of an intact genesis.json, and nothing for any other
# file.
genesis_time() {
  [ "$(tr -d ' \t\r\n' <"$1" | head -c 1)" = "{" ] &&
    [ "$(tail -c 16 "$1" | tr -d ' \t\r\n' | tail -c 1)" = "}" ] &&
    grep -q '"config"' "$1" && grep -q '"alloc"' "$1" &&
    [ "$(grep -o '"timestamp"' "$1" | wc -l)" = 1 ] || return
  time=$(grep -oE '"timestamp"[[:space:]]*:[^,}]*' "$1" | sed 's/^[^:]*://' | tr -d ' \t\r')
  time=$(echo "$time" | grep -E '^("(0x[0-9a-fA-F]{1,15}|0|[1-9][0-9]{0,17})"|0|[1-9][0-9]{0,17})$' | tr -d '"')
  [ -n "$time" ] && echo $((time))
}

fetch_config() {
  rm -rf "$new"
  mkdir -p "$new"
  fetch genesis.json "$GENESIS_JSON_URL" || return
  fetch enodes.txt "$ENODES_TXT_URL" || return
  problem="enodes.txt has no enode"
  grep -q 'enode://' "$new/enodes.txt" || return
  problem="genesis.json isn't a complete genesis file"
  published=$(genesis_time "$new/genesis.json")
}

has_chain() { [ -n "$(find /data/db/ /data/static_files/ -type f 2>/dev/null | head -n 1)" ]; }

disk_can_start() { [ -s "$spec/genesis.json" ] && [ -s "$spec/enodes.txt" ]; }

start_from_disk() {
  echo "$1 Starting with the config on the disk."
  rm -rf "$new"
  exit 0
}

ready() {
  echo "The network config is ready."
  exit 0
}

echo "Checking the network config at $GENESIS_JSON_URL"
while true; do
  on_disk=$([ -s "$spec/genesis.json" ] && genesis_time "$spec/genesis.json")
  if has_chain && [ ! -s "$spec/genesis.json" ]; then
    problem="The disk has chain data but no genesis.json, so its network is unknown. Restore $spec/genesis.json, or empty the disk."
  elif ! fetch_config; then
    if disk_can_start && { has_chain || [ -n "$on_disk" ]; }; then
      start_from_disk "Can't get a valid config ($problem)."
    fi
  # Only two intact genesis files with different times prove that the disk holds
  # an older network. Anything less certain leaves the disk alone.
  elif [ -n "$on_disk" ] && [ "$published" -gt "$on_disk" ]; then
    echo "DELETING the chain data on the disk. Its network's genesis time is $on_disk, the published network's is $published."
    # db goes last, so an interrupted or failed delete starts again.
    (cd /data && rm -rf static_files rocksdb blobstore exex txpool-transactions-backup.rlp && rm -rf db) || exit 1
    rm -rf "$spec" && mv "$new" "$spec" && ready
  elif ! has_chain; then
    rm -rf "$spec" && mv "$new" "$spec" && ready
  elif cmp -s "$new/genesis.json" "$spec/genesis.json"; then
    disk_can_start && start_from_disk "The disk already has this network's config."
    mv "$new/enodes.txt" "$spec/" && rm -rf "$new" && ready
  else
    problem="The genesis on the disk isn't the published one, and isn't known to be older. Empty the disk by hand if it should run the published network."
    disk_can_start && start_from_disk "WARNING: $problem"
  fi
  echo "WAITING for the network's config, $(($(date +%s) - started)) s so far. The client starts once it is ready. $problem"
  sleep 10
done
