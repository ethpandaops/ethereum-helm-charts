spec=/data/testnet_spec
new=/data/testnet_spec.new
started=$(date +%s)
# A shell running as PID 1 ignores SIGTERM unless it traps it.
trap 'exit 143' TERM

fetch() {
  wget -q -T 30 -O "$new/$1" "$2" 2>/tmp/error && return
  problem="$1: $(tail -n 1 /tmp/error)"
  return 1
}

# An SSZ state starts with its genesis time, validators root and slot.
header() { head -c 48 | od -An -v -tx1 | tr -d ' \n'; }
genesis_time() { echo $((0x$(echo "$1" | sed 's/^\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\).*/\8\7\6\5\4\3\2\1/'))); }
setting() { [ "$(grep -c "^$1:" "$2")" = 1 ] && sed -nE "s/^$1:[[:space:]]*(0|[1-9][0-9]{0,11})[[:space:]]*(#.*)?\$/\1/p" "$2"; }

# is_genesis <header> <config.yaml>: a state at slot 0 whose genesis time is
# the one in the config. An empty, damaged or mixed-up file doesn't pass.
is_genesis() {
  [ ${#1} = 96 ] && [ "$(echo "$1" | cut -c81-)" = 0000000000000000 ] && [ -f "$2" ] || return
  earliest=$(setting MIN_GENESIS_TIME "$2")
  delay=$(setting GENESIS_DELAY "$2")
  [ "$(echo "$earliest,$delay" | grep -cE '^[1-9][0-9]*,[0-9]+$')" = 1 ] &&
    [ "$(genesis_time "$1")" = $((earliest + delay)) ]
}

fetch_config() {
  rm -rf "$new"
  mkdir -p "$new"
  fetch config.yaml "$CONFIG_YAML_URL" || return
  fetch bootstrap_nodes.txt "$BOOTSTRAP_NODES_TXT_URL" || return
  fetch deposit_contract_block.txt "$DEPOSIT_CONTRACT_BLOCK_URL" || return
  problem="bootstrap_nodes.txt has no ENR"
  grep -q 'enr:' "$new/bootstrap_nodes.txt" || return
  problem="deposit_contract_block.txt isn't a block number"
  grep -qE '^[0-9]+$' "$new/deposit_contract_block.txt" || return
  published=$(wget -q -T 30 -O - "$GENESIS_SSZ_URL" 2>/tmp/error | header)
  problem="genesis.ssz: $(tail -n 1 /tmp/error)"
  [ -n "$published" ] || return
  problem="genesis.ssz isn't the genesis state config.yaml describes"
  is_genesis "$published" "$new/config.yaml"
}

fetch_genesis() {
  fetch genesis.ssz "$GENESIS_SSZ_URL" || return
  problem="genesis.ssz changed while it was downloaded"
  [ "$(header <"$new/genesis.ssz")" = "$published" ]
}

# A client that failed on its first start leaves only tiny database files.
has_chain() { [ -n "$(find /data/beacon/chain_db/ /data/beacon/freezer_db/ /data/beacon/blobs_db/ -type f -size +8k 2>/dev/null | head -n 1)" ]; }

disk_can_start() { [ -s "$spec/config.yaml" ] && [ -s "$spec/deposit_contract_block.txt" ] && [ -s "$spec/genesis.ssz" ]; }

start_from_disk() {
  echo "$1 Starting with the config on the disk."
  rm -rf "$new"
  exit 0
}

ready() {
  echo "The network config is ready."
  exit 0
}

echo "Checking the network config at $CONFIG_YAML_URL"
while true; do
  on_disk=$([ -s "$spec/genesis.ssz" ] && header <"$spec/genesis.ssz")
  if has_chain && [ -z "$on_disk" ]; then
    problem="The disk has chain data but no genesis.ssz, so its network is unknown. Restore $spec/genesis.ssz, or empty the disk."
  elif ! fetch_config; then
    if disk_can_start && { has_chain || is_genesis "$on_disk" "$spec/config.yaml"; }; then
      start_from_disk "Can't get a valid config ($problem)."
    fi
  # Only two intact genesis states with different times prove that the disk
  # holds an older network. Anything less certain leaves the disk alone.
  elif is_genesis "$on_disk" "$spec/config.yaml" && [ "$(genesis_time "$published")" -gt "$(genesis_time "$on_disk")" ]; then
    if fetch_genesis; then
      echo "DELETING the chain data on the disk. Its network's genesis time is $(genesis_time "$on_disk"), the published network's is $(genesis_time "$published")."
      # chain_db goes last, so an interrupted or failed delete starts again.
      rm -rf /data/beacon/freezer_db /data/beacon/blobs_db && rm -rf /data/beacon/chain_db || exit 1
      rm -rf "$spec" && mv "$new" "$spec" && ready
    fi
  elif ! has_chain; then
    fetch_genesis && rm -rf "$spec" && mv "$new" "$spec" && ready
  elif [ "$on_disk" = "$published" ]; then
    if disk_can_start && [ -s "$spec/bootstrap_nodes.txt" ] && is_genesis "$on_disk" "$spec/config.yaml"; then
      start_from_disk "The disk already has this network's config."
    fi
    mv "$new"/* "$spec/" && rmdir "$new" && ready
  else
    problem="The genesis on the disk isn't the published one, and isn't known to be older. Empty the disk by hand if it should run the published network."
    disk_can_start && start_from_disk "WARNING: $problem"
  fi
  echo "WAITING for the network's config, $(($(date +%s) - started)) s so far. The client starts once it is ready. $problem"
  sleep 10
done
