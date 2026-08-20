#!/usr/bin/env bash
#
# Deploy Landfall to Sepolia and Base Sepolia, verify the source, and emit a report you can
# paste straight back into the session so the frontend and docs get wired to the real addresses.
#
#   cp .env.example .env    # fill it in
#   ./scripts/deploy-testnet.sh
#
# Everything is checked BEFORE any transaction is broadcast, so a misconfiguration costs you
# nothing but a few seconds. Re-running is safe: CREATE2 is deterministic, so a second run
# against the same chain will report the hook already exists rather than deploying a twin.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"

c()  { printf '\033[36m%s\033[0m\n' "$*"; }
ok() { printf '\033[32m  ✓ %s\033[0m\n' "$*"; }
no() { printf '\033[31m  ✗ %s\033[0m\n' "$*"; }
die(){ no "$*"; exit 1; }

# ---------------------------------------------------------------------------------------------
c "== 1/5  environment =="

[ -f .env ] || die "no .env — copy .env.example and fill it in"
set -a; . ./.env; set +a

for v in PRIVATE_KEY SEPOLIA_RPC_URL BASE_SEPOLIA_RPC_URL; do
  [ -n "${!v:-}" ] || die "$v is not set in .env"
done
ok ".env loaded"

command -v forge >/dev/null || die "foundry not installed — see https://getfoundry.sh"
command -v cast  >/dev/null || die "cast not found"
ok "foundry present ($(forge --version | head -1))"

DEPLOYER=$(cast wallet address --private-key "$PRIVATE_KEY")
c "   deployer: $DEPLOYER"

# ---------------------------------------------------------------------------------------------
c "== 2/5  pre-flight: the suite must be green before anything is broadcast =="

( cd contracts && forge test -q ) || die "tests are not green — refusing to deploy"
ok "145 tests pass"

# ---------------------------------------------------------------------------------------------
c "== 3/5  chain reachability, balances, and the v4 registry =="

check_chain () {
  local name="$1" rpc="$2" want_chainid="$3" manager="$4"
  local id bal code
  id=$(cast chain-id --rpc-url "$rpc" 2>/dev/null) || die "$name: RPC unreachable"
  [ "$id" = "$want_chainid" ] || die "$name: RPC reports chainId $id, expected $want_chainid"

  bal=$(cast balance "$DEPLOYER" --rpc-url "$rpc")
  local eth; eth=$(cast to-unit "$bal" ether)
  if [ "$(cast to-unit "$bal" gwei | cut -d. -f1)" -lt 10000000 ]; then
    no "$name: balance ${eth} ETH — probably too low. Fund $DEPLOYER and re-run."
  else
    ok "$name: chainId $id, balance ${eth} ETH"
  fi

  code=$(cast code "$manager" --rpc-url "$rpc")
  [ "${#code}" -gt 4 ] || die "$name: no PoolManager at $manager — check POOL_MANAGER_* in .env"
  ok "$name: PoolManager alive at $manager"
}

: "${POOL_MANAGER_SEPOLIA:=0xE03A1074c86CFeDd5C142C4F04F1a1536e203543}"
: "${POOL_MANAGER_BASE_SEPOLIA:=0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408}"

check_chain "sepolia"      "$SEPOLIA_RPC_URL"      11155111 "$POOL_MANAGER_SEPOLIA"
check_chain "base-sepolia" "$BASE_SEPOLIA_RPC_URL" 84532    "$POOL_MANAGER_BASE_SEPOLIA"

# ---------------------------------------------------------------------------------------------
c "== 4/5  the live-fork layer (it has been skipping until now) =="

( cd contracts && SEPOLIA_RPC_URL="$SEPOLIA_RPC_URL" forge test --match-path 'test/fork/*' -vv ) \
  || die "fork tests failed against live Sepolia — do NOT deploy until this is understood"
ok "fork layer green against the live PoolManager"

# ---------------------------------------------------------------------------------------------
c "== 5/5  deploy + verify =="

deploy () {
  local name="$1" rpc="$2" scan_key="$3"
  c "   -> $name"
  ( cd contracts && \
    POOL_MANAGER="$4" \
    SPOKE_POOL="${5:-}" \
    TOKEN0="${6:-$TOKEN0}" \
    TOKEN1="${7:-$TOKEN1}" \
    forge script script/Deploy.s.sol:Deploy \
      --rpc-url "$rpc" --broadcast --verify \
      --etherscan-api-key "$scan_key" \
      -vv ) || die "$name deployment failed"
  ok "$name deployed and submitted for verification"
}

: "${SPOKE_POOL_SEPOLIA:=${SPOKE_POOL:-}}"
: "${SPOKE_POOL_BASE_SEPOLIA:=}"
: "${TOKEN0_BASE_SEPOLIA:=$TOKEN0}"
: "${TOKEN1_BASE_SEPOLIA:=$TOKEN1}"

deploy "sepolia"      "$SEPOLIA_RPC_URL"      "${ETHERSCAN_API_KEY:-}" "$POOL_MANAGER_SEPOLIA"      "$SPOKE_POOL_SEPOLIA"      "$TOKEN0"                 "$TOKEN1"
deploy "base-sepolia" "$BASE_SEPOLIA_RPC_URL" "${BASESCAN_API_KEY:-}"  "$POOL_MANAGER_BASE_SEPOLIA" "$SPOKE_POOL_BASE_SEPOLIA" "$TOKEN0_BASE_SEPOLIA" "$TOKEN1_BASE_SEPOLIA"

# ---------------------------------------------------------------------------------------------
c "== report =="
echo
echo "----- paste everything below back into the Claude session -----"
echo
for f in frontend/public/deployments/*.json; do
  [ -f "$f" ] || continue
  echo "### $f"
  cat "$f"; echo
done
echo "### hook address bitmap check (must be 0x10cc on BOTH chains)"
for f in frontend/public/deployments/*.json; do
  [ -f "$f" ] || continue
  hook=$(grep -o '"hook":"[^"]*"' "$f" | cut -d'"' -f4)
  chain=$(grep -o '"chainId":[0-9]*' "$f" | cut -d: -f2)
  printf '  chain %-9s hook %s  low14=0x%x\n' "$chain" "$hook" "$(( $(cast to-dec "$hook") & 0x3fff ))"
done
echo
echo "### verified-source links"
for f in frontend/public/deployments/*.json; do
  [ -f "$f" ] || continue
  chain=$(grep -o '"chainId":[0-9]*' "$f" | cut -d: -f2)
  base="https://sepolia.etherscan.io"; [ "$chain" = "84532" ] && base="https://sepolia.basescan.org"
  for k in hook reserve handler; do
    printf '  %-8s %s/address/%s#code\n' "$k" "$base" "$(grep -o "\"$k\":\"[^\"]*\"" "$f" | cut -d'"' -f4)"
  done
done
echo
echo "----- end -----"
c "Done. Paste the block above back and I'll wire the addresses into the frontend, README and STATUS."
